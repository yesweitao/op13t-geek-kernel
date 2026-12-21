# 可持续维护指南

## 一、仓库结构与职责

- `.github/workflows/build-op13t-geek.yml`：Kleaf/Bazel 构建、Kconfig 校验、硬 ABI 门禁、AnyKernel3 打包与 Release 发布
- `scripts/apply_patches.sh`：移除受保护导出、集成 KernelSU/SUSFS/Droidspaces/Baseband-guard/IPv6_NAT_FIX，以及两项 SM8750 关键修复（`disable_seccomp()` 与 `drm_atomic_check_valid_clones()`）
- `scripts/merge_fragments.py`：合并 `configs/*.fragment` 生成 `common/geek_defconfig.fragment`
- `scripts/verify_kconfig.sh`：校验 `.config` 与 `Image`，生成 `config_diff_vs_emira.txt`
- `scripts/check_abi_gate.sh`：逐符号对比 `Module.symvers` 与 `common/android/abi_gki_aarch64.stg`，漂移大于 0 直接失败
- `scripts/pack_anykernel3.sh`：AnyKernel3 `20261027` 打包与相对路径 `.sha256`

## 二、日常升级要点

1. **升级 GKI 分支（`os_patch_level`）**
   - 保持 `2026-10`（`6.6.143`）作为稳健基线；切到新分支（如 `lts`）前先用默认开关试跑 CI。
   - **必须通过**：`check_abi_gate.sh` 输出 `0` 漂移，且日志确认以下三项生效：
     - `Patched drm_atomic_check_valid_clones() -> return 0`
     - `Fixed disable_seccomp() 6.6 branch: removed fatal fake->sighand = NULL`（或 `already safe` / `NEED_BACKPORT_COMPAT`）
     - `verify_kconfig.sh` 无 `[MISS]`
2. **升级 `ksu_ref` / `susfs_commit`**
   - 建议每次仅升一项并保留上一个可用 Release tag 作为回退基线。
   - `apply_patches.sh` 内置的 `disable_seccomp()` 检查会同时适配 `susfs4ksu`、`WildKernels` 与上游 `tiann/KernelSU`；若未来 `app_profile.c` 结构变化导致脚本报 `ERROR: could not find 6.6 branch or NEED_BACKPORT_COMPAT`，先人工核对上游 `disable_seccomp()` 实现再更新正则。
3. **新增 Kconfig 选项**
   - 先确认该符号在 `android15-6.6` 对应子版本的 `Kconfig` 中真实存在（防止 `olddefconfig` 静默丢弃或校验失败）。
   - 可能影响核心结构体（`sk_buff`、`net`、`net_device`、`task_struct`、`rq`、`cfs_rq`、`block` 等）的选项，一律放进默认关闭的 `*-experimental.fragment`。
   - 新增默认 `=y` 的原生模块时，同步检查 `common/modules.bzl` 是否需剔除同名 `.ko`。

## 三、刷机前与刷机后验收清单

### 刷机前
- 确认手机侧 `boot_a` / `init_boot_a` 备份完好
- `sha256sum -c op13t-*.zip.sha256` 通过
- 查看产物 `abi_gate_report.txt` 确认为 `0` 漂移
- 刷入目标始终为当前活跃插槽（`boot_a`）

### 刷机后
- `uname -r` 与 `lsmod | wc -l`（预期 ~680 个模块全部加载）
- Display / DRM：`logcat -d | grep -cE "AtomicCommit failed|NullCommit|COMMIT failed"` 为 `0`，`dmesg | grep -c "failed valid clone"` 为 `0`
- Root / 模块：`/data/adb/ksud debug info`（`uapi_version: 7`）、`/data/adb/ksu/bin/ksu_susfs show version`、`/data/adb/ksu/bin/znctl status`（`modules_with_issue: 0`）
- 特性：`sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc`、`/proc/filesystems`、`/proc/self/ns/`、`/proc/sysvipc/`

## 四、常见故障快速定位

| 现象 | 原因 | 处理 |
|---|---|---|
| `check_abi_gate.sh` 失败 | 新选项或补丁改动了 GKI 核心结构体 CRC | 查看 `abi_gate_report.txt`，移除或转入实验开关后重编 |
| 解锁进桌面后几秒空指针重启（`seccomp_filter_release -> _raw_spin_lock_irq`） | 上游 `susfs4ksu` 在 `6.6` 同时写了 `PF_EXITING` 与 `fake->sighand = NULL` | 确认 `apply_patches.sh` 已移除 `fake->sighand = NULL;` |
| 开机后黑屏-亮屏循环闪屏 | `drm_atomic_check_valid_clones` 拒绝 SM8750 CWB `mask 0x5`（`-EINVAL`） | 确认 `apply_patches.sh` 已绕过 `drm_atomic_check_valid_clones()` |
| 模块（Zygisk Next / LSPosed 等）全部未启动 | 从其他 KSU 分支切换过来时 `/data/adb/ksud` UAPI 不匹配（`ksud` 10ms 退出） | 安装并打开一次官方 `me.weishu.kernelsu` v3.3.x 更新 `ksud` 后再重启 |
| `/proc/config.gz` 显示 `CONFIG_IP6_NF_NAT=n` | `IPv6_NAT_FIX.patch` 仅修改 `config_data` 显示值 | 用 `ip6tables -t nat -L -n` 实测，功能本身已开启 |
| `dmesg` 出现 `baseband_guard: ... marked as untrusted` | BBG 正常拦截/标记非信任域访问 | 正常安全日志，无需关闭 |

## 五、文档卫生与变更纪律

- 提交前确认不包含个人域名、测试密码、设备码、内网 IP 段或私有调试记录。
- 改完 `scripts/*.sh` 后先运行 `bash -n scripts/*.sh` 并对 Python 内嵌块做回归验证再推送。
- 每次修复重大问题同步更新本指南与 `README.md`，保持文档与 CI 真实行为一致。
