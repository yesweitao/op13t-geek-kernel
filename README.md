# op13t-geek-kernel

一加 13T（`PKX110` / `OP60F5L1` / `SM8750`）专属 GKI `android15-6.6` 极客内核 GitHub Actions 自动构建仓库。

- 完整特性对比与极客玩法：[docs/features-and-playbooks.md](docs/features-and-playbooks.md)
- 持续维护、ABI 排障与升级手册：[docs/maintenance.md](docs/maintenance.md)

## 一加 13T 硬件与基线

| 项目 | 实测值 |
|---|---|
| 机型 / 代号 | `PKX110` / `OP60F5L1` / `SM8750` (`sun`) |
| 系统 | Android 16 (SDK 36), `PKX110_16.0.5.701(CN01)`, Vendor Android 15 |
| 原机基线参考 | `6.6.147-android15-8` (`emira@Lotus`，配置存档见 `configs/baseline-emira-6.6.147.config`) |
| Vendor 模块 vermagic | `6.6.89-android15-8-o-g150ad402bfda-4k`（KMI：`android15-8`） |
| 当前已验证产物 | `6.6.143-android15-8-maybe-dirty-4k`（`android15-6.6-2026-10`, `LTO_CLANG_THIN=y`, `682` 厂商 `.ko` 正常加载） |
| Root / 隐身 | `tiann/KernelSU` `3.3.2`（built-in, `uapi: 7`）+ `SUSFS v2.4.0`（10 项全开）+ `Baseband-guard` |
| 分区 | `boot_a` (96MB, GKI Image) / `init_boot_a` (8MB, ramdisk) |

基线配置存档：[configs/baseline-emira-6.6.147.config](configs/baseline-emira-6.6.147.config)（SHA256: `051391694e3bae8786a179e6419ba068f3c298f5b0be91147b87faa5d54ea42c`）。

## 注入特性与默认开关（KMI ABI 安全版）

| 模块 | 文件 | 默认 | 说明 |
|---|---|---|---|
| KernelSU + SUSFS | `configs/base-susfs-ksu.fragment` | 开 | `tiann/KernelSU` 3.3.x（`aa2bf79f...`）+ `susfs4ksu` `gki-android15-6.6`（`5391c3b9...`），含 `selinux_hide.c` Clang 6.6 `-Werror` 修复与 `disable_seccomp()` 空指针保护 |
| 原生 Docker / LXC | `configs/docker-lxc.fragment` | 开 | `PID_NS` / `USER_NS` / `IPC_NS` / `SYSVIPC` / `POSIX_MQUEUE` / `DEVTMPFS` / `BINFMT_MISC` / `OVERLAY_FS` / `MACVLAN` / `IP_SET`（配套 Droidspaces-OSS kABI 保护补丁；`CFS_BANDWIDTH` 会改动 `sched.h` 破坏 ABI，已移除） |
| Baseband-guard | `configs/bbg.fragment` | 开 | `vc-teahouse/Baseband-guard` LSM，编入 `CONFIG_LSM="...selinux,baseband_guard..."`，拦截基带与关键分区未授权写入 |
| 网络增强 | `configs/net-geek.fragment` | 开 | 默认 `TCP BBR` + 默认队列 `fq`、`CAKE`/`FQ_CODEL`、`IP_SET`（65534）、`IPv6 NAT`（`IPv6_NAT_FIX.patch` 仅改写 `/proc/config.gz` 显示为 `n`，实际功能已启用）、`TTL/HL`、`MACVLAN`/`VXLAN`/`WIREGUARD`（`IPVLAN` 会拉入 `NET_L3_MASTER_DEV` 破坏 ABI，已移除） |
| 文件系统增强 | `configs/fs-geek.fragment` | 开 | `NTFS3`（POSIX ACL）、`SquashFS`（zlib/xz/zstd/xattr）、`CIFS`/`SMB3`（xattr/POSIX） |
| 实验性 cgroup | `configs/docker-cgroup-experimental.fragment` | 关 | `CGROUP_PIDS` / `CGROUP_DEVICE`，可能偏移 KMI ABI |
| 实验性 BBRv3 | `apply_patches.sh` | 关 | 回移补丁修改 `tcp.h`，可能破坏 GKI ABI |
| 实验性 nftables | `configs/nftables.fragment` | 关 | `NF_TABLES` 修改 `struct sk_buff`/`struct net`，破坏 `android15-6.6` GKI ABI |
| 实验性文件系统 | `configs/fs-experimental.fragment` | 关 | `BTRFS_FS` / `NFS_FS`，可能破坏 GKI ABI |
| 虚拟化扩展 | `configs/virt-usb-geek.fragment` | 关 | 可选 `VHOST_NET` / `VFIO` |
| LTO | workflow `lto_mode` | `thin` | 正式日用推荐 `thin`；调试验证可选 `none` |

## 已集成的关键稳定性补丁

1. **硬 GKI ABI 门禁**：[scripts/check_abi_gate.sh](scripts/check_abi_gate.sh) 在打包前逐符号比对构建 `Module.symvers` 与 `common/android/abi_gki_aarch64.stg`，`drifted > 0` 直接阻断出包。
2. **修复 `susfs4ksu 5391c3b9` 在 `6.6.143` 的空指针重启**：[scripts/apply_patches.sh](scripts/apply_patches.sh) 检查 `common/kernel/seccomp.c`，若 `seccomp_filter_release()` 调用 `sighand->siglock`，自动移除 `disable_seccomp()` 6.6 分支的 `fake->sighand = NULL;`，仅保留 `PF_EXITING`。
3. **修复 SM8750 CWB 闪屏循环**：[scripts/apply_patches.sh](scripts/apply_patches.sh) 绕过 `common/drivers/gpu/drm/drm_atomic_helper.c` 中 `drm_atomic_check_valid_clones()`（原厂 `6.6.89` `msm_drm.ko` 未为 CWB `Virtual-1` 填充 `possible_clones`，会触发 `-EINVAL` -> SDM `NullCommit` 黑帧复位）。
4. **AnyKernel3 20261027 兼容**：[scripts/pack_anykernel3.sh](scripts/pack_anykernel3.sh) 使用大写 `BLOCK` / `IS_SLOT_DEVICE` / `RAMDISK_COMPRESSION` / `PATCH_VBMETA_FLAG`，`.sha256` 使用相对文件名。
5. **移除受保护导出限制**：自动清理 `common/android/abi_gki_protected_exports_*` 与 `BUILD.bazel` / `modules.bzl` 中的 `protected_modules`。

## 使用方式

1. 打开 GitHub 仓库 → **Actions** → **Build OP13T Geek Kernel (android15-6.6)** → **Run workflow**
2. 保持默认参数即可构建已验证的稳健极客版
3. 等待构建完成（约 25~45 分钟），在 **Releases** 或 **Artifacts** 下载：
   - `op13t-*.zip` + `.sha256`（AnyKernel3 刷机包）
   - `built.config` / `config_verify_report.txt` / `config_diff_vs_emira.txt` / `abi_gate_report.txt` / `Module.symvers`

## 刷入、首次切换与回滚

- **校验**：`sha256sum -c op13t-*.zip.sha256` 且确认 `abi_gate_report.txt` 为 `0` 漂移
- **刷入**：通过 KernelSU Manager 或 Kernel Flasher 刷入**当前活跃插槽 `boot_a`**（自动保留 `init_boot_a` ramdisk）
- **从 SukiSU-Ultra 等分支首次切换注意**：务必安装官方 `me.weishu.kernelsu` `v3.3.x` 管理器并打开一次更新 `/data/adb/ksud` 至 `uapi: 7`，**然后再次重启一次**，否则旧版 `ksud` 会因 UAPI 不匹配跳过全部模块脚本（Zygisk Next / LSPosed 等均不会启动）
- **回滚（若异常）**：进 Fastboot 刷回备份：
  ```bash
  fastboot flash boot_a boot_a_emira_6.6.147.img
  fastboot reboot
  ```
