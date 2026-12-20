#!/usr/bin/env bash
set -euo pipefail

# Package built kernel Image into a flashable AnyKernel3 zip for OnePlus 13T (PKX110 / SM8750).
KERNEL_DIR="${1:?usage: pack_anykernel3.sh <kernel_dir> <work_dir> <out_dir> <zip_name>}"
WORK_DIR="${2:?}"
OUT_DIR="${3:?}"
ZIP_NAME="${4:?}"

IMAGE_FILE="$(find "$KERNEL_DIR/bazel-bin/common" -maxdepth 3 -name Image -type f 2>/dev/null | head -n1 || true)"
if [ -z "$IMAGE_FILE" ] || [ ! -f "$IMAGE_FILE" ]; then
  echo "ERROR: built kernel Image not found under $KERNEL_DIR/bazel-bin/common" >&2
  exit 1
fi

AK3_DIR="$WORK_DIR/AnyKernel3"
rm -rf "$AK3_DIR"
git clone --depth=1 https://github.com/osm0sis/AnyKernel3.git "$AK3_DIR"
rm -rf "$AK3_DIR/.git" "$AK3_DIR/.github" "$AK3_DIR/README.md"

cat > "$AK3_DIR/anykernel.sh" << 'EOF'
### AnyKernel3 Ramdisk Mod Script
properties() { '
kernel.string=OP13T Geek Kernel (GKI android15-6.6 / KernelSU + SUSFS + Docker/LXC)
do.devicecheck=0
do.modules=0
do.systemless=1
do.cleanup=1
do.cleanuponabort=0
device.name1=PKX110
device.name2=OP60F5L1
device.name3=sun
supported.versions=15,16
supported.patchlevels=
'; }

BLOCK=boot;
IS_SLOT_DEVICE=auto;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

. tools/ak3-core.sh;

ui_print " ";
ui_print "Flashing OP13T Geek Kernel (GKI android15-6.6)...";
ui_print "Ensure you backed up boot_a & init_boot_a before flashing!";
ui_print " ";

split_boot;
flash_boot;
EOF

cp "$IMAGE_FILE" "$AK3_DIR/Image"
mkdir -p "$OUT_DIR"
ZIP_PATH="$OUT_DIR/${ZIP_NAME}.zip"
(
  cd "$AK3_DIR"
  zip -r9 "$ZIP_PATH" . -x '*.DS_Store'
)
(cd "$OUT_DIR" && sha256sum "${ZIP_NAME}.zip" > "${ZIP_NAME}.zip.sha256")
echo "[+] Packaged: $ZIP_PATH ($(du -h "$ZIP_PATH" | cut -f1))"
cat "${ZIP_PATH}.sha256"
