# 特性对比与极客玩法手册

本文档基于一加 13T（`PKX110` / `SM8750`）实测运行结果整理，说明本内核相对官方 GKI / `emira@Lotus`（`6.6.147`、`6.6.164`）基线解除的限制与常见玩法。

## 一、解除的限制对比

| 能力 | 官方 GKI / `emira@Lotus` 基线 | 本仓库极客内核 |
|---|---|---|
| 容器命名空间与 IPC | 关闭 `SYSVIPC`、`POSIX_MQUEUE`、`USER_NS`、`PID_NS`、`DEVTMPFS` | 全量开启（含 Droidspaces kABI 补丁，`0` ABI 漂移） |
| 默认 TCP 拥塞控制与队列 | `cubic` + `pfifo_fast` | 默认 `bbr` + `fq`（另内置 `cake`、`fq_codel`、`bic`、`westwood`、`htcp`） |
| 高级网络与隧道 | 关闭 `IP_SET`、`MACVLAN`、`VXLAN`、`NET_SCH_CAKE`、`IP6_NF_NAT` | 全量开启（`IP_SET_MAX=65534`；`IP6_NF_NAT` 经 `IPv6_NAT_FIX.patch` 在 `/proc/config.gz` 显示为 `n`） |
| 外设与网络文件系统 | 关闭 `NTFS3_FS`、`SQUASHFS`、`CIFS` | 全量内置（`NTFS3` 含 POSIX ACL、`SquashFS` 含 xz/zstd/xattr、`CIFS`/`SMB3` 含 xattr/POSIX） |
| 分区/基带防护 | 无 `Baseband-guard` | 启用 `CONFIG_BBG=y`（`selinux,baseband_guard` LSM） |
| 编译优化 | `LTO_NONE` | 默认 `LTO_CLANG_THIN=y` |
| 受保护符号导出 | 受 `abi_gki_protected_exports_*` 限制 | 已移除受保护列表，兼容 `vendor_dlkm` 驱动 |
| Root 与隐身 | SukiSU-Ultra 分支 | `tiann/KernelSU` `3.3.2` (`uapi: 7`) + `SUSFS v2.4.0`（10 项特性全开） |

> 为确保与原厂 `6.6.89` `vendor_dlkm` 模块（`msm_drm`、`msm_kgsl`、`qca_cld3_peach_v2` 等）100% KMI ABI 兼容，`CFS_BANDWIDTH`、`CGROUP_PIDS`、`CGROUP_DEVICE`、`NF_TABLES`、`IPVLAN`、`BTRFS_FS`、`NFS_FS`、`BBRv3` 均默认保持关闭，仅作为 CI 可选实验开关保留。

---

## 二、常见玩法与命令参考

### 1. 原生 Linux 容器（Docker / LXC / Droidspaces）

前置检查：

```sh
ls -la /proc/self/ns/ /proc/sysvipc/
cat /proc/filesystems | grep -E "overlay|mqueue|devtmpfs"
```

挂载 POSIX 消息队列（若未挂载）：

```sh
mkdir -p /dev/mqueue
chmod 1777 /dev/mqueue
mount -t mqueue none /dev/mqueue
```

可运行内容：
- Debian / Arch / Ubuntu 原生 rootfs 容器（支持 `systemd`、`dbus`、SysV 共享内存应用）
- 本地 `code-server`、编译工具链、数据库、自动化服务
- 配合 `binfmt_misc` 运行异构架构二进制
- 配合 `macvlan` / `vxlan` / `veth` / `bridge` 规划独立容器网络

### 2. 原生挂载外设与局域网存储（免 FUSE / 第三方 App）

```sh
# Type-C NTFS 移动硬盘/U盘
mkdir -p /mnt/ntfs
mount -t ntfs3 -o rw,iocharset=utf8 /dev/block/sdX1 /mnt/ntfs

# NAS SMB3 / CIFS 共享
mkdir -p /mnt/nas
mount -t cifs //NAS_IP/share /mnt/nas -o vers=3.0,username=USER,password=PASS,iocharset=utf8

# Linux 镜像 / 固件包
mkdir -p /mnt/sqfs
mount -t squashfs -o ro,loop /sdcard/image.squashfs /mnt/sqfs
```

### 3. 网络加速、队列整形与大规则分流

```sh
# 确认当前拥塞控制与默认队列
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc net.ipv4.tcp_fastopen

# 在线切换推荐参数（老版本镜像未编译 CONFIG_DEFAULT_FQ 时使用）
sysctl -w net.core.default_qdisc=fq
sysctl -w net.ipv4.tcp_fastopen=3

# 对指定单队列接口挂载 CAKE 抗 bufferbloat（避免直接替换多队列 wlan0 的 root mq）
tc qdisc replace dev rmnet_ipa0 root cake
```

`ipset`（上限 `65534`）支持 `hash:ip` / `hash:net` / `hash:ip,port` / `bitmap:*` / `list:set`，可用于大规模透明代理分流或防火墙规则集。`ip6tables -t nat` 实际可用，可用 `ip6tables -t nat -L -n` 核对。

### 4. eBPF / BTF / Kprobes 可观测与排障

已内置 `CONFIG_BPF_SYSCALL=y`、`CONFIG_BPF_JIT_ALWAYS_ON=y`、`CONFIG_DEBUG_INFO_BTF=y`、`CONFIG_KPROBES=y`、`CONFIG_IKCONFIG_PROC=y`，可配合 CO-RE eBPF 工具进行延迟追踪、系统调用分析与网络丢包定位。

### 5. 虚拟机通信（`vhost-vsock`）

`/dev/vhost-vsock` 已就绪，可用于宿主与容器/虚拟机之间的无网卡低延迟通信。注：SM8750 平台走 Gunyah/pKVM 固件路径，用户态默认不暴露标准 `/dev/kvm`。

### 6. KernelSU + SUSFS 与开机调优脚本

常用自检命令：

```sh
/data/adb/ksud --version
/data/adb/ksud debug info
/data/adb/ksud feature list
/data/adb/ksu/bin/ksu_susfs show version
/data/adb/ksu/bin/ksu_susfs show enabled_features
/data/adb/ksu/bin/znctl status
```

可选隐藏 `-maybe-dirty` 内核后缀（需在 `susfs4ksu` 配置或启动脚本中按需开启）：

```sh
/data/adb/ksu/bin/ksu_susfs set_uname "6.6.143-android15-8-4k" default
```

可选可逆开机调优脚本（放到 `/data/adb/service.d/op13t_geek_opt.sh`，`chmod 0755`）：

```sh
#!/system/bin/sh
sysctl -w net.core.default_qdisc=fq 2>/dev/null || true
sysctl -w net.ipv4.tcp_fastopen=3 2>/dev/null || true
if ! grep -q " /dev/mqueue mqueue " /proc/mounts 2>/dev/null; then
  mkdir -p /dev/mqueue 2>/dev/null || true
  chmod 1777 /dev/mqueue 2>/dev/null || true
  mount -t mqueue none /dev/mqueue 2>/dev/null || true
fi
```
