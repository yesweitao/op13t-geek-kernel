# op13t-geek-kernel

一加 13T（`PKX110` / `OP60F5L1` / `SM8750`）专属 GKI `android15-6.6` 极客内核 GitHub Actions 自动构建仓库。

## 一加 13T 实测基线（2026-12-20）

| 项目 | 实测值 |
|---|---|
| 机型 / 代号 | `PKX110` / `OP60F5L1` / `SM8750` (`sun`) |
| 系统 | Android 16 (SDK 36), `PKX110_16.0.5.701(CN01)`, Vendor Android 15 |
| 当前内核 | `6.6.147-android15-8-g8c34ba09bf7f-abogki500782043-4k` (`emira@Lotus`) |
| Vendor 模块 vermagic | `6.6.89-android15-8-o-g150ad402bfda-4k`（KMI：`android15-8`） |
| Root / 隐身 | KernelSU `3.3.0-117-g251936c6` (built-in, `uapi: 4`) + SUSFS `v2.3.0` |
| 分区 | `boot_a` (96MB, GKI Image) / `init_boot_a` (8MB, ramdisk) |
| 已保存基线备份（手机端） | `/sdcard/Download/kernel_backup/boot_a_emira_6.6.147.img`、`init_boot_a_emira.img` |

基线配置已落库：[configs/baseline-emira-6.6.147.config](configs/baseline-emira-6.6.147.config)（SHA256: `051391694e3bae8786a179e6419ba068f3c298f5b0be91147b87faa5d54ea42c`）。

## 注入的极客特性

| 模块 | 文件 | 默认 | 说明 |
|---|---|---|---|
| KernelSU + SUSFS | `configs/base-susfs-ksu.fragment` | 开 | 沿用 `tiann/KernelSU` 3.3.x（`aa2bf79f...`）+ `susfs4ksu` `gki-android15-6.6`（`5391c3b9...`），含 `selinux_hide.c` Clang 6.6 `-Werror` 修复 |
| 原生 Docker / LXC | `configs/docker-lxc.fragment` | 开 | `PID_NS` / `USER_NS` / `IPC_NS` / `SYSVIPC` / `POSIX_MQUEUE` / `DEVTMPFS` / `BINFMT_MISC` / `OVERLAY_FS` / `CFS_BANDWIDTH` / `MACVLAN` / `IP_SET`，配套 Droidspaces-OSS `fix_sysvipc_kabi_6_7_8.patch` 与 `fix_anon_dev_order_6.6.patch` 保护 KMI ABI 与 Play Integrity |
| 实验性 cgroup 子系统 | `configs/docker-cgroup-experimental.fragment` | 关 | `CGROUP_PIDS` / `CGROUP_DEVICE`，可能偏移 KMI ABI，仅在自行验证后开启 |
| Baseband-guard | `configs/bbg.fragment` | 开 | `vc-teahouse/Baseband-guard` LSM，拦截基带与关键分区未授权写入 |
| 网络增强 + BBRv3 | `configs/net-geek.fragment` | 开 | 默认拥塞控制 `bbr`（尝试应用 `android15-6.6` BBRv3 回移补丁，失败自动回退内置 BBR）、`CAKE`/`FQ`、`IP_SET`、`IPv6 NAT`、`TTL/HL`、`MACVLAN`/`IPVLAN`/`VXLAN` |
| 原生 nftables | `configs/nftables.fragment` | 开 | `NF_TABLES` + 核心 `NFT_*` 规则集（兼容新式 `sing-box` / `mihomo`） |
| 文件系统增强 | `configs/fs-geek.fragment` | 开 | `NTFS3`、`BTRFS`、`SquashFS` (XZ/ZSTD)、`CIFS` (SMB)、`NFSv4` |
| 虚拟化扩展 | `configs/virt-usb-geek.fragment` | 关 | 可选 `VHOST_NET` / `VFIO` |
| LTO | workflow `lto_mode` | `thin` | 正式日用推荐 `thin`；调试验证可选 `none` |

## 使用方式

1. 打开 GitHub 仓库 → **Actions** → **Build OP13T Geek Kernel (android15-6.6)** → **Run workflow**
2. 按需勾选开关（默认已选好稳健极客版 + KernelSU 3.3.x + SUSFS + Docker/LXC）
3. 等待构建完成（约 25~45 分钟），在 **Releases** 或 **Artifacts** 下载：
   - `op13t-*.zip`（AnyKernel3 刷机包）
   - `built.config` / `config_verify_report.txt` / `config_diff_vs_emira.txt` / `Module.symvers`

## 刷入与回滚

- **刷入**：通过 KernelSU Manager 或支持 AnyKernel3 的工具刷入 zip（会自动保留 `init_boot_a` ramdisk）
- **核对**：重启后检查 `uname -r`、`/data/adb/ksud --version`、`/data/adb/ksu/bin/ksu_susfs show version`、Wi-Fi/相机/指纹/蓝牙、`docker info` 或 `lxc-checkconfig`
- **回滚（若异常卡开机）**：进 Fastboot 刷回原机备份：
  ```bash
  fastboot flash boot_a boot_a_emira_6.6.147.img
  fastboot reboot
  ```

## 说明

- 本仓库默认移除 `common/android/abi_gki_protected_exports_*` 并清理 `BUILD.bazel` / `modules.bzl` 中的受保护导出列表，防止 `vendor_dlkm` 驱动加载失败。
- `enable_docker_lxc` 已集成 Droidspaces-OSS 的 `SYSVIPC` kABI 保护补丁，但不同厂商的闭源模块仍建议先小步验证再切主力机。
