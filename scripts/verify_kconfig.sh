#!/usr/bin/env bash
set -euo pipefail

# Verify resolved .config + Image sanity and diff against baseline emira 6.6.147 config.
KERNEL_DIR="${1:?usage: verify_kconfig.sh <kernel_dir> <out_dir> <baseline_config>}"
OUT_DIR="${2:?}"
BASELINE_CFG="${3:?}"

mkdir -p "$OUT_DIR"

CONFIG_FILE=""
for candidate in \
  "$KERNEL_DIR/bazel-bin/common/kernel_aarch64_config/out_dir/.config" \
  "$KERNEL_DIR/out/.config"; do
  if [ -f "$candidate" ]; then CONFIG_FILE="$candidate"; break; fi
done
if [ -z "$CONFIG_FILE" ]; then
  CONFIG_FILE="$(find "$KERNEL_DIR/bazel-bin/common" -maxdepth 4 -name .config -type f 2>/dev/null | head -n1 || true)"
fi

if [ -z "$CONFIG_FILE" ] || [ ! -f "$CONFIG_FILE" ]; then
  echo "ERROR: could not locate generated .config" >&2
  exit 1
fi

cp "$CONFIG_FILE" "$OUT_DIR/built.config"
echo "[+] Copied .config -> $OUT_DIR/built.config"

# Hard assertions
must_have=(
  "CONFIG_ARM64_4K_PAGES=y"
  "CONFIG_KSU=y"
)
[ "${ENABLE_SUSFS:-true}" = "true" ] && must_have+=("CONFIG_KSU_SUSFS=y")
[ "${ENABLE_DOCKER_LXC:-true}" = "true" ] && must_have+=(
  "CONFIG_PID_NS=y"
  "CONFIG_USER_NS=y"
  "CONFIG_IPC_NS=y"
  "CONFIG_SYSVIPC=y"
  "CONFIG_POSIX_MQUEUE=y"
  "CONFIG_DEVTMPFS=y"
  "CONFIG_OVERLAY_FS=y"
)
[ "${ENABLE_BBG:-true}" = "true" ] && must_have+=("CONFIG_BBG=y")
[ "${ENABLE_NET_GEEK:-true}" = "true" ] && must_have+=("CONFIG_DEFAULT_BBR=y" "CONFIG_IP_SET=y" "CONFIG_NET_SCH_CAKE=y")
[ "${ENABLE_NFTABLES:-true}" = "true" ] && must_have+=("CONFIG_NF_TABLES=y")

FAIL=0
REPORT="$OUT_DIR/config_verify_report.txt"
{
  echo "=== Required Kconfig checks ==="
  for entry in "${must_have[@]}"; do
    if grep -qxF "$entry" "$CONFIG_FILE"; then
      echo "  [OK]   $entry"
    else
      echo "  [MISS] $entry"
      FAIL=1
    fi
  done
  echo ""
  echo "=== Key extras status ==="
  grep -E '^(CONFIG_(LTO_|DEFAULT_TCP_CONG|DEFAULT_FQ|NET_SCH_DEFAULT|CGROUP_PIDS|CGROUP_DEVICE|NTFS3_FS|BTRFS_FS|SQUASHFS|CIFS|NFS_FS|VHOST_NET|VFIO|MACVLAN|IPVLAN|VXLAN|NF_TABLES|KSU_SUSFS|BBG)|# CONFIG_(LTO_|CGROUP_PIDS|CGROUP_DEVICE|KSU_SUSFS|BBG|NF_TABLES) is not set)' "$CONFIG_FILE" | sort || true
} | tee "$REPORT"

# Check Image exists & SUSFS symbol presence
IMAGE_FILE="$(find "$KERNEL_DIR/bazel-bin/common" -maxdepth 3 -name Image -type f 2>/dev/null | head -n1 || true)"
if [ -n "$IMAGE_FILE" ] && [ -f "$IMAGE_FILE" ]; then
  echo "[+] Built Image: $IMAGE_FILE ($(stat -c%s "$IMAGE_FILE") bytes)" | tee -a "$REPORT"
  if [ "${ENABLE_SUSFS:-true}" = "true" ]; then
    SUSFS_HITS="$(strings "$IMAGE_FILE" | grep -c 'susfs:' || true)"
    echo "[+] SUSFS string hits in Image: $SUSFS_HITS" | tee -a "$REPORT"
    if [ "$SUSFS_HITS" -eq 0 ]; then
      echo "ERROR: ENABLE_SUSFS=true but Image has 0 'susfs:' strings!" >&2
      FAIL=1
    fi
  fi
fi

# Generate diff vs baseline config from real 13T
if [ -f "$BASELINE_CFG" ]; then
  python3 - "$BASELINE_CFG" "$CONFIG_FILE" "$OUT_DIR/config_diff_vs_emira.txt" << 'PY'
import pathlib, sys
def parse(p):
    out = {}
    for line in pathlib.Path(p).read_text(encoding="utf-8", errors="replace").splitlines():
        if line.startswith("CONFIG_") and "=" in line:
            k, v = line.split("=", 1)
            out[k] = v
        elif line.startswith("# CONFIG_") and line.endswith(" is not set"):
            k = line[2:].split(" ", 1)[0]
            out[k] = "n"
    return out
a = parse(sys.argv[1])
b = parse(sys.argv[2])
keys = sorted(set(a) | set(b))
lines = ["# Diff: baseline (emira 6.6.147) -> built geek kernel\n"]
changed = 0
for k in keys:
    va, vb = a.get(k, "<absent>"), b.get(k, "<absent>")
    if va != vb:
        lines.append(f"{k}: {va} -> {vb}\n")
        changed += 1
lines.insert(1, f"# Total changed symbols: {changed}\n\n")
pathlib.Path(sys.argv[3]).write_text("".join(lines), encoding="utf-8")
print(f"[+] Diff vs baseline: {changed} symbols -> {sys.argv[3]}")
PY
fi

exit "$FAIL"
