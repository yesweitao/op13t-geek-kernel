#!/usr/bin/env bash
set -euo pipefail

# Hard KMI/ABI gate: compare built Module.symvers CRCs against stock
# android/abi_gki_aarch64.stg in the synced android15-6.6 tree.
# Fails with non-zero exit if any exported symbol CRC drifts from stock.

KERNEL_DIR="${1:?usage: check_abi_gate.sh <kernel_dir> <out_dir>}"
OUT_DIR="${2:?}"
ALLOW_DRIFT="${ALLOW_ABI_DRIFT:-false}"

mkdir -p "$OUT_DIR"

SYMVERS="$KERNEL_DIR/bazel-bin/common/kernel_aarch64/Module.symvers"
if [ ! -s "$SYMVERS" ]; then
  SYMVERS="$(find "$KERNEL_DIR/bazel-bin/common" -maxdepth 4 -name Module.symvers -type f -size +0 2>/dev/null | head -n1 || true)"
fi
if [ -z "$SYMVERS" ] || [ ! -s "$SYMVERS" ]; then
  echo "ERROR: Module.symvers not found under $KERNEL_DIR/bazel-bin/common" >&2
  exit 1
fi

STG="$KERNEL_DIR/common/android/abi_gki_aarch64.stg"
if [ ! -s "$STG" ]; then
  STG="$(find -L "$KERNEL_DIR/common" -maxdepth 4 -name 'abi_gki_aarch64.stg' -type f -size +0 2>/dev/null | head -n1 || true)"
fi
if [ -z "$STG" ] || [ ! -s "$STG" ]; then
  echo "WARNING: abi_gki_aarch64.stg not found; skipping ABI gate" >&2
  exit 0
fi

OURS="$OUT_DIR/.abi_ours.tsv"
STOCK="$OUT_DIR/.abi_stock.tsv"
JOINED="$OUT_DIR/.abi_joined.tsv"
DRIFT="$OUT_DIR/.abi_drift.tsv"
REPORT="$OUT_DIR/abi_gate_report.txt"

awk -F'\t' 'NF>=2 && $1 ~ /^0x/ {print $2"\t"$1}' "$SYMVERS" \
  | perl -F'\t' -lane 'printf "%s\t0x%08x\n", $F[0], hex($F[1]) if @F >= 2' \
  | LC_ALL=C sort -u > "$OURS"

awk '
  /^elf_symbol \{/ {insym=1; nm=""; crc=""; next}
  insym && /^[[:space:]]*name:[[:space:]]*"/ {nm=$0; sub(/.*name:[[:space:]]*"/, "", nm); sub(/".*/, "", nm); next}
  insym && /^[[:space:]]*crc:[[:space:]]*0x/ {crc=$2; next}
  insym && /^\}/ {if (nm != "" && crc != "") print nm"\t"crc; insym=0; next}
' "$STG" \
  | perl -F'\t' -lane 'printf "%s\t0x%08x\n", $F[0], hex($F[1]) if @F >= 2' \
  | LC_ALL=C sort -u > "$STOCK"

LC_ALL=C join -t $'\t' -1 1 -2 1 "$OURS" "$STOCK" > "$JOINED"
awk -F'\t' '$2 != $3' "$JOINED" > "$DRIFT"

COMPARED="$(wc -l < "$JOINED")"
DRIFTED="$(wc -l < "$DRIFT")"

{
  echo "=== GKI ABI Gate Report ==="
  echo "symvers:  $SYMVERS"
  echo "stock:    $STG"
  echo "compared: $COMPARED"
  echo "drifted:  $DRIFTED"
  if [ "$DRIFTED" -gt 0 ]; then
    echo ""
    echo "Drifting symbols (first 80):"
    head -n 80 "$DRIFT" | awk -F'\t' '{printf "  %s  ours=%s  stock=%s\n", $1, $2, $3}'
  fi
} | tee "$REPORT"

rm -f "$OURS" "$STOCK" "$JOINED" "$DRIFT"

if [ "$DRIFTED" -gt 0 ]; then
  if [ "$ALLOW_DRIFT" = "true" ]; then
    echo "WARNING: ABI gate found $DRIFTED drifted symbol(s), continuing because ALLOW_ABI_DRIFT=true" >&2
    exit 0
  fi
  echo "ERROR: ABI gate FAILED ($DRIFTED symbol CRCs differ from stock GKI android15-6.6)! Refusing to package bootloop-prone kernel." >&2
  exit 1
fi

echo "[+] ABI gate PASSED: 0/$COMPARED symbol CRCs differ from stock GKI."
