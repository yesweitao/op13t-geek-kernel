#!/usr/bin/env bash
set -euo pipefail

# Inject KernelSU + SUSFS + Docker/LXC (KABI-safe) + BBG + BBRv3 + IPv6 NAT fix
# into an android15-6.6 GKI kernel tree.
#
# Expected env vars:
#   KERNEL_DIR          (path to synced repo root containing common/)
#   REPO_ROOT           (path to op13t-geek-kernel repo)
#   WORK_DIR            (scratch dir for external patch repos)
#   KSU_REF             (commit SHA or tag for tiann/KernelSU, e.g. aa2bf79f... or v3.3.2)
#   SUSFS_COMMIT        (commit SHA for simonpunk/susfs4ksu gki-android15-6.6)
#   ENABLE_SUSFS        (true|false)
#   ENABLE_DOCKER_LXC   (true|false)
#   ENABLE_CGROUP_EXP   (true|false)
#   ENABLE_BBG          (true|false)
#   ENABLE_NET_GEEK     (true|false)
#   ENABLE_BBRV3        (true|false)
#   ENABLE_NFTABLES     (true|false)
#   ENABLE_FS_GEEK      (true|false)
#   ENABLE_VIRT_USB     (true|false)

KERNEL_DIR="${KERNEL_DIR:?KERNEL_DIR required}"
REPO_ROOT="${REPO_ROOT:?REPO_ROOT required}"
WORK_DIR="${WORK_DIR:?WORK_DIR required}"

KSU_REF="${KSU_REF:-aa2bf79f14b2ccb416f6e9cf5cc7ff3d76210e15}"
SUSFS_COMMIT="${SUSFS_COMMIT:-5391c3b97e52e2b3554893cec6ee57f9f921dd61}"
ENABLE_SUSFS="${ENABLE_SUSFS:-true}"
ENABLE_DOCKER_LXC="${ENABLE_DOCKER_LXC:-true}"
ENABLE_CGROUP_EXP="${ENABLE_CGROUP_EXP:-false}"
ENABLE_BBG="${ENABLE_BBG:-true}"
ENABLE_NET_GEEK="${ENABLE_NET_GEEK:-true}"
ENABLE_BBRV3="${ENABLE_BBRV3:-true}"
ENABLE_NFTABLES="${ENABLE_NFTABLES:-true}"
ENABLE_FS_GEEK="${ENABLE_FS_GEEK:-true}"
ENABLE_FS_EXP="${ENABLE_FS_EXP:-false}"
ENABLE_VIRT_USB="${ENABLE_VIRT_USB:-false}"

COMMON_DIR="$KERNEL_DIR/common"
mkdir -p "$WORK_DIR"

retry_clone() {
  local url="$1" dest="$2"
  local attempt
  for attempt in 1 2 3 4 5; do
    rm -rf "$dest"
    if git clone --depth=1 "$url" "$dest"; then
      return 0
    fi
    echo "[!] clone failed ($attempt/5) for $url, retrying in $((attempt * 5))s..."
    sleep $((attempt * 5))
  done
  echo "ERROR: failed to clone $url" >&2
  return 1
}

fetch_and_checkout() {
  local dir="$1" ref="$2"
  if [ -z "$ref" ]; then return 0; fi
  if git -C "$dir" rev-parse --verify "${ref}^{commit}" >/dev/null 2>&1; then
    git -C "$dir" checkout --force "$ref"
    return 0
  fi
  git -C "$dir" fetch --depth=1 origin "$ref" || git -C "$dir" fetch --depth=1 origin "refs/tags/${ref}"
  git -C "$dir" checkout --force FETCH_HEAD
}

echo "=== [1/7] Remove GKI protected exports (required for vendor_dlkm modules) ==="
rm -rf "$COMMON_DIR"/android/abi_gki_protected_exports_*
if [ -f "$COMMON_DIR/BUILD.bazel" ]; then
  perl -pi -e 's/^\s*"protected_exports_list"\s*:\s*"android\/abi_gki_protected_exports_aarch64",\s*$//;' "$COMMON_DIR/BUILD.bazel"
  perl -pi -e 's/^\s*protected_module_names_list\s*=\s*":[A-Za-z0-9_]*_protected_module_names",\s*$//;' "$COMMON_DIR/BUILD.bazel"
fi
if [ -f "$COMMON_DIR/modules.bzl" ]; then
  sed -i 's/^protected_modules = \[.*\]/protected_modules = []/' "$COMMON_DIR/modules.bzl"
fi

echo "=== [2/7] Fetch WildKernels/kernel_patches (helper patches) ==="
KP_DIR="$WORK_DIR/kernel_patches"
retry_clone "https://github.com/WildKernels/kernel_patches.git" "$KP_DIR"

echo "=== [3/7] Setup KernelSU ($KSU_REF) ==="
KSU_DIR="$KERNEL_DIR/KernelSU"
retry_clone "https://github.com/tiann/KernelSU.git" "$KSU_DIR"
fetch_and_checkout "$KSU_DIR" "$KSU_REF"
echo "[+] KernelSU HEAD: $(git -C "$KSU_DIR" rev-parse --short HEAD)"

# Link KernelSU into common/drivers/kernelsu via KernelSU's own setup logic
(
  cd "$KERNEL_DIR"
  bash -c '
    set -euo pipefail
    ln -sfn ../../KernelSU/kernel common/drivers/kernelsu
    if ! grep -q "kernelsu" common/drivers/Makefile; then
      echo "obj-\$(CONFIG_KSU) += kernelsu/" >> common/drivers/Makefile
    fi
    if ! grep -q "drivers/kernelsu/Kconfig" common/drivers/Kconfig; then
      sed -i "/endmenu/i\\source \"drivers/kernelsu/Kconfig\"" common/drivers/Kconfig
    fi
  '
)

echo "=== [4/7] Setup SUSFS ($ENABLE_SUSFS) ==="
if [ "$ENABLE_SUSFS" = "true" ]; then
  SUSFS_DIR="$WORK_DIR/susfs4ksu"
  rm -rf "$SUSFS_DIR"
  git clone --depth=1 --branch gki-android15-6.6 https://gitlab.com/simonpunk/susfs4ksu.git "$SUSFS_DIR"
  if [ -n "$SUSFS_COMMIT" ]; then
    fetch_and_checkout "$SUSFS_DIR" "$SUSFS_COMMIT"
  fi
  echo "[+] SUSFS HEAD: $(git -C "$SUSFS_DIR" rev-parse --short HEAD)"

  # Prefer WildKernels' vendored 10_enable_susfs_for_ksu.patch when it dry-runs clean
  # against modern tiann/KernelSU selinux_hide.c; otherwise fall back to susfs4ksu's copy.
  WK_KSU_PATCH="$WORK_DIR/wk_10_enable_susfs_for_ksu.patch"
  UPSTREAM_KSU_PATCH="$SUSFS_DIR/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch"
  curl -fsSL "https://raw.githubusercontent.com/WildKernels/GKI_KernelSU_SUSFS/main/.github/patches/susfs-ksu/10_enable_susfs_for_ksu.patch" -o "$WK_KSU_PATCH" || true

  (
    cd "$KSU_DIR"
    PATCH_TO_USE="$UPSTREAM_KSU_PATCH"
    if [ -s "$WK_KSU_PATCH" ] && patch -p1 --dry-run --forward -f < "$WK_KSU_PATCH" >/dev/null 2>&1; then
      PATCH_TO_USE="$WK_KSU_PATCH"
      echo "[*] Using WildKernels vendored 10_enable_susfs_for_ksu.patch"
    else
      echo "[*] Using upstream susfs4ksu 10_enable_susfs_for_ksu.patch"
    fi
    patch -p1 --forward < "$PATCH_TO_USE"
    if REJ="$(find . -name '*.rej' -print -quit)" && [ -n "$REJ" ]; then
      echo "ERROR: SUSFS KernelSU patch left rejects: $REJ" >&2
      cat "$REJ" >&2
      exit 1
    fi
  )

  # Apply kernel-side SUSFS files and patch
  cp "$SUSFS_DIR/kernel_patches/fs/"* "$COMMON_DIR/fs/"
  cp "$SUSFS_DIR/kernel_patches/include/linux/"* "$COMMON_DIR/include/linux/"
  (
    cd "$COMMON_DIR"
    patch -p1 --forward < "$SUSFS_DIR/kernel_patches/50_add_susfs_in_gki-android15-6.6.patch"
    if REJ="$(find . -name '*.rej' -print -quit)" && [ -n "$REJ" ]; then
      echo "ERROR: SUSFS kernel patch left rejects: $REJ" >&2
      cat "$REJ" >&2
      exit 1
    fi
  )
fi

# Fix OnePlus 13T (SM8750) screen black/on flicker loop caused by CWB (Virtual-1 + DSI-1, mask 0x5).
# Stock vendor msm_drm.ko (vermagic 6.6.89) predates upstream drm_atomic_check_valid_clones() and
# does not populate possible_clones for Concurrent Writeback encoders, causing -EINVAL (-22)
# -> SDM NullCommit blank frames. Emira/OnePlus 6.6.164 GKI images also omit this check.
DRM_ATOMIC_HELPER_C="$COMMON_DIR/drivers/gpu/drm/drm_atomic_helper.c"
if [ -f "$DRM_ATOMIC_HELPER_C" ]; then
  python3 - "$DRM_ATOMIC_HELPER_C" << 'PY'
import pathlib, re, sys

p = pathlib.Path(sys.argv[1])
src = p.read_text()
pat = re.compile(
    r"(static int drm_atomic_check_valid_clones\(struct drm_atomic_state \*state,\s*struct drm_crtc \*crtc\)\s*\{)"
    r".*?"
    r"(\n\})",
    re.S,
)
m = pat.search(src)
if not m:
    print("[*] drm_atomic_check_valid_clones() not present in drm_atomic_helper.c; skipping")
    raise SystemExit(0)
replacement = (
    m.group(1)
    + "\n\t/* Out-of-tree qcom/oplus msm_drm (6.6.89) CWB omits possible_clones. */\n"
    + "\treturn 0;"
    + m.group(2)
)
new_src = src[:m.start()] + replacement + src[m.end():]
assert "failed valid clone check" not in new_src[m.start():m.start() + len(replacement)]
if new_src != src:
    p.write_text(new_src)
    print("[+] Patched drm_atomic_check_valid_clones() -> return 0 (fixes CWB -EINVAL flicker)")
else:
    print("[+] drm_atomic_check_valid_clones() already bypassed")
PY
fi

# Guard against upstream susfs4ksu 5391c3b9 setting BOTH fake->flags |= PF_EXITING
# AND fake->sighand = NULL in disable_seccomp() on 6.6. On android15-6.6-2026-10
# (which backports 5346453405bf), seccomp_filter_release() calls
# spin_lock_irq(&tsk->sighand->siglock), so fake->sighand = NULL panics on every
# setresuid() for root-allowed apps / manager.
APP_PROFILE_C="$KSU_DIR/kernel/policy/app_profile.c"
SECCOMP_C="$COMMON_DIR/kernel/seccomp.c"
if [ -f "$APP_PROFILE_C" ] && [ -f "$SECCOMP_C" ]; then
  python3 - "$SECCOMP_C" "$APP_PROFILE_C" << 'PY'
import pathlib, re, sys

seccomp_path = pathlib.Path(sys.argv[1])
app_profile_path = pathlib.Path(sys.argv[2])

seccomp_src = seccomp_path.read_text()
m_rel = re.search(r"void\s+seccomp_filter_release\s*\([^)]*\)\s*\{.*?\n\}", seccomp_src, re.S)
if not m_rel:
    raise SystemExit("ERROR: seccomp_filter_release() not found in kernel/seccomp.c")
rel_body = m_rel.group(0)
uses_sighand_lock = "sighand->siglock" in rel_body
checks_pf_exiting = "PF_EXITING" in rel_body
print(f"[*] seccomp_filter_release(): checks_pf_exiting={checks_pf_exiting}, uses_sighand_lock={uses_sighand_lock}")

txt = app_profile_path.read_text()
# Only adjust the hardcoded >= KERNEL_VERSION(6, 6, 0) branch produced by susfs4ksu;
# upstream tiann/KernelSU uses NEED_BACKPORT_COMPAT runtime detection and is left untouched.
pat = re.compile(
    r"(#(?:if|elif)\s+LINUX_VERSION_CODE\s*>=\s*KERNEL_VERSION\(\s*6\s*,\s*6\s*,\s*0\s*\)\s*\n)"
    r"(.*?)"
    r"(?=\n#(?:elif|else|endif)\b)",
    re.S,
)
m = pat.search(txt)
if m:
    hdr, body = m.group(1), m.group(2)
    if uses_sighand_lock:
        new_body = re.sub(r"^[ \t]*fake->sighand\s*=\s*NULL;[ \t]*\n?", "", body, flags=re.M)
        if "fake->flags |= PF_EXITING;" not in new_body:
            new_body = new_body.rstrip() + "\n    fake->flags |= PF_EXITING;"
        if re.search(r"fake->sighand\s*=\s*NULL", new_body):
            raise SystemExit("ERROR: fake->sighand = NULL still present in 6.6 branch!")
        if new_body != body:
            txt = txt[:m.start(2)] + new_body + txt[m.end(2):]
            app_profile_path.write_text(txt)
            print("[+] Fixed disable_seccomp() 6.6 branch: removed fatal fake->sighand = NULL (kept PF_EXITING)")
        else:
            print("[+] disable_seccomp() 6.6 branch already safe (PF_EXITING only)")
    else:
        new_body = re.sub(r"^[ \t]*fake->flags\s*\|=\s*PF_EXITING;[ \t]*\n?", "", body, flags=re.M)
        if "fake->sighand = NULL;" not in new_body:
            new_body = new_body.rstrip() + "\n    fake->sighand = NULL;"
        if new_body != body:
            txt = txt[:m.start(2)] + new_body + txt[m.end(2):]
            app_profile_path.write_text(txt)
            print("[+] Adjusted disable_seccomp() 6.6 branch: fake->sighand = NULL (kernel lacks PF_EXITING/siglock backport)")
        else:
            print("[+] disable_seccomp() 6.6 branch already matches legacy kernel contract")
    # Print final block for build log audit
    m2 = pat.search(app_profile_path.read_text())
    print("--- final disable_seccomp() 6.6 branch ---")
    print(m2.group(1) + m2.group(2))
    print("------------------------------------------")
else:
    if "NEED_BACKPORT_COMPAT" in txt:
        print("[*] disable_seccomp() uses upstream NEED_BACKPORT_COMPAT runtime check")
    else:
        raise SystemExit("ERROR: could not find 6.6 branch or NEED_BACKPORT_COMPAT in app_profile.c")
PY
fi

# Fix selinux_hide.c clang -Werror (-Wpointer-bool-conversion) on 6.6+
while IFS= read -r -d '' f; do
  if grep -q "extern void security_dump_masked_av_fn" "$f"; then
    echo "[*] Patching $f (extern-function form for clang 6.6+)"
    sed -i 's/if (security_dump_masked_av_fn)/if (\&security_dump_masked_av_fn)/g' "$f"
    sed -i 's/if (security_dump_masked_av_fn != NULL)/if (\&security_dump_masked_av_fn != NULL)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn)/if (\&context_struct_compute_av_fn)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn != NULL)/if (\&context_struct_compute_av_fn != NULL)/g' "$f"
  elif grep -q "if (security_dump_masked_av_fn" "$f"; then
    echo "[*] Patching $f (pointer form for clang 6.6+)"
    sed -i 's/if (security_dump_masked_av_fn)/if (security_dump_masked_av_fn != NULL)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn)/if (context_struct_compute_av_fn != NULL)/g' "$f"
  fi
  if grep -q "^static int security_context_to_sid_with_policy" "$f"; then
    sed -i 's/^static int security_context_to_sid_with_policy/int security_context_to_sid_with_policy/g' "$f"
    sed -i 's/^static int security_sid_to_context_with_policy/int security_sid_to_context_with_policy/g' "$f"
    sed -i 's/^static int security_sid_to_context_force/int security_sid_to_context_force/g' "$f"
  fi
done < <(find "$KERNEL_DIR" -name selinux_hide.c -not -path '*/.git/*' -print0)

echo "=== [5/7] Setup Docker / LXC (Droidspaces-OSS KABI-safe patches: $ENABLE_DOCKER_LXC) ==="
if [ "$ENABLE_DOCKER_LXC" = "true" ]; then
  DS_DIR="$WORK_DIR/Droidspaces-OSS"
  retry_clone "https://github.com/ravindu644/Droidspaces-OSS.git" "$DS_DIR"
  (
    cd "$COMMON_DIR"
    SYSV_PATCH="$DS_DIR/Documentation/resources/kernel-patches/GKI/below-kernel-6.12/001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch"
    echo "[*] Applying SYSVIPC kABI fix for android15-6.6"
    patch -p1 --forward < "$SYSV_PATCH"

    ANON_PATCH="$KP_DIR/common/droidspaces/fix_anon_dev_order_6.6.patch"
    if [ -f "$ANON_PATCH" ]; then
      echo "[*] Applying fix_anon_dev_order_6.6.patch"
      patch -p1 --forward < "$ANON_PATCH"
      defcfg="arch/arm64/configs/gki_defconfig"
      if grep -qx 'CONFIG_POSIX_MQUEUE=y' "$defcfg"; then
        sed -i 's/FS_USERNS_MOUNT | FS_ANON_DEV_HIGH,/FS_USERNS_MOUNT,/' ipc/mqueue.c || true
      fi
      if grep -qx 'CONFIG_DEVTMPFS=y' "$defcfg"; then
        sed -i '/^\t\.fs_flags = FS_ANON_DEV_HIGH,$/d' drivers/base/devtmpfs.c || true
      fi
    fi

    USERNS_GUARD="$KP_DIR/common/droidspaces/0001-Guard-USER_NS-for-non-root-users.patch"
    if [ -f "$USERNS_GUARD" ] && patch -p1 --dry-run --forward -f < "$USERNS_GUARD" >/dev/null 2>&1; then
      echo "[*] Applying 0001-Guard-USER_NS-for-non-root-users.patch"
      patch -p1 --forward < "$USERNS_GUARD"
    else
      echo "[!] Skipping USER_NS guard patch (not applicable cleanly on this sublevel)"
    fi

    if REJ="$(find . -name '*.rej' -print -quit)" && [ -n "$REJ" ]; then
      echo "ERROR: Docker/LXC patch left rejects: $REJ" >&2
      cat "$REJ" >&2
      exit 1
    fi
  )
fi

echo "=== [6/7] Setup Baseband-guard ($ENABLE_BBG) & Networking patches (BBRv3=$ENABLE_BBRV3) ==="
if [ "$ENABLE_BBG" = "true" ]; then
  (
    cd "$KERNEL_DIR"
    curl -fsSL --retry 5 --retry-delay 5 --connect-timeout 30 \
      https://raw.githubusercontent.com/vc-teahouse/Baseband-guard/main/setup.sh | bash
    sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' common/security/Kconfig
    grep -q "baseband_guard" common/security/Kconfig
    echo "[+] Baseband-guard integrated"
  )
fi

if [ "$ENABLE_NET_GEEK" = "true" ]; then
  IPV6_NAT_PATCH="$KP_DIR/common/IPv6_NAT_FIX.patch"
  if [ -f "$IPV6_NAT_PATCH" ]; then
    (
      cd "$COMMON_DIR"
      if patch -p1 --dry-run --forward -f < "$IPV6_NAT_PATCH" >/dev/null 2>&1; then
        echo "[*] Applying IPv6_NAT_FIX.patch"
        patch -p1 --forward < "$IPV6_NAT_PATCH"
      else
        echo "[!] IPv6_NAT_FIX.patch already applied or context differs; skipping"
      fi
    )
  fi
fi

if [ "$ENABLE_BBRV3" = "true" ]; then
  BBRV3_PATCH="$KP_DIR/common/bbrv3/0001-net-tcp-backport-BBRv3-to-android15-6.6.patch"
  if [ -f "$BBRV3_PATCH" ]; then
    (
      cd "$COMMON_DIR"
      if patch -p1 --dry-run --forward -f < "$BBRV3_PATCH" >/dev/null 2>&1; then
        echo "[*] Applying BBRv3 backport for android15-6.6"
        patch -p1 --forward < "$BBRV3_PATCH"
      else
        echo "[!] WARNING: BBRv3 patch did not dry-run cleanly on this sublevel; falling back to stock BBR"
      fi
    )
  fi
fi

echo "=== [7/7] Merge Kconfig fragments -> common/geek_defconfig.fragment ==="
FRAGS=("$REPO_ROOT/configs/base-susfs-ksu.fragment")
[ "$ENABLE_DOCKER_LXC" = "true" ] && FRAGS+=("$REPO_ROOT/configs/docker-lxc.fragment")
[ "$ENABLE_CGROUP_EXP" = "true" ] && FRAGS+=("$REPO_ROOT/configs/docker-cgroup-experimental.fragment")
[ "$ENABLE_NET_GEEK" = "true" ] && FRAGS+=("$REPO_ROOT/configs/net-geek.fragment")
[ "$ENABLE_NFTABLES" = "true" ] && FRAGS+=("$REPO_ROOT/configs/nftables.fragment")
[ "$ENABLE_FS_GEEK" = "true" ] && FRAGS+=("$REPO_ROOT/configs/fs-geek.fragment")
[ "$ENABLE_FS_EXP" = "true" ] && FRAGS+=("$REPO_ROOT/configs/fs-experimental.fragment")
[ "$ENABLE_BBG" = "true" ] && FRAGS+=("$REPO_ROOT/configs/bbg.fragment")
[ "$ENABLE_VIRT_USB" = "true" ] && FRAGS+=("$REPO_ROOT/configs/virt-usb-geek.fragment")

python3 "$REPO_ROOT/scripts/merge_fragments.py" "$COMMON_DIR/geek_defconfig.fragment" "${FRAGS[@]}"

# If SUSFS is disabled, override SUSFS keys cleanly
if [ "$ENABLE_SUSFS" != "true" ]; then
  sed -i 's/^CONFIG_KSU_SUSFS.*/# & disabled/' "$COMMON_DIR/geek_defconfig.fragment"
  python3 - "$COMMON_DIR/geek_defconfig.fragment" << 'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
lines = [l for l in p.read_text().splitlines() if "CONFIG_KSU_SUSFS" not in l]
lines.append("# CONFIG_KSU_SUSFS is not set")
p.write_text("\n".join(lines) + "\n")
PY
fi

# Strip any module names from common/modules.bzl that we compiled as built-in (=y)
if [ -f "$COMMON_DIR/modules.bzl" ]; then
  python3 - "$COMMON_DIR/modules.bzl" "$COMMON_DIR/geek_defconfig.fragment" << 'PY'
import pathlib, re, sys
mod_bzl = pathlib.Path(sys.argv[1])
frag_txt = pathlib.Path(sys.argv[2]).read_text()
# Common GKI modules that can collide when turned =y
candidates = {
    "CONFIG_NETFS_SUPPORT=y": "fs/netfs/netfs.ko",
    "CONFIG_CIFS=y": "fs/smb/client/cifs.ko",
    "CONFIG_NTFS3_FS=y": "fs/ntfs3/ntfs3.ko",
    "CONFIG_BTRFS_FS=y": "fs/btrfs/btrfs.ko",
    "CONFIG_SQUASHFS=y": "fs/squashfs/squashfs.ko",
    "CONFIG_NFS_FS=y": "fs/nfs/nfs.ko",
    "CONFIG_VHOST_NET=y": "drivers/vhost/vhost_net.ko",
}
drop = [ko for cfg, ko in candidates.items() if cfg in frag_txt]
if drop:
    txt = mod_bzl.read_text()
    for ko in drop:
        new_txt, n = re.subn(rf'^\s*"{re.escape(ko)}",?\s*\n', "", txt, flags=re.M)
        if n:
            print(f"[*] Dropped built-in {ko} from modules.bzl ({n} hit)")
            txt = new_txt
    mod_bzl.write_text(txt)
PY
fi

echo "[+] Patch & config injection complete."
