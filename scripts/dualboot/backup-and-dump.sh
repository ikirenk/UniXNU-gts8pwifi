#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause-Patent
# Read-only backup and hardware-fact collector for Galaxy Tab S8+ (SM-X800, gts8pwifi).
# Run on your Linux PC while the tablet is connected in TWRP over ADB.
# Writes NOTHING to the tablet's flash.
set -euo pipefail

ADB="${ADB:-adb}"
if [ "${1:-}" != "" ]; then
    OUT="$1"
elif [ -d /run/media/tiebreaker/a ] && [ -w /run/media/tiebreaker/a ]; then
    OUT="/run/media/tiebreaker/a/smx800-backup"
else
    OUT="./smx800-backup"
fi

command -v "$ADB" >/dev/null 2>&1 || { echo "ERROR: adb not found in PATH" >&2; exit 1; }

echo "== Checking ADB connection..."
"$ADB" get-state >/dev/null 2>&1 || { echo "ERROR: no ADB device connected (boot into TWRP first)" >&2; exit 1; }

CODENAME="$("$ADB" shell 'getprop ro.product.device' | tr -d '\r')"
MODEL="$("$ADB" shell 'getprop ro.boot.em.model' | tr -d '\r')"
BL="$("$ADB" shell 'getprop ro.bootloader' | tr -d '\r')"
echo "Device: codename='$CODENAME' model='$MODEL' bootloader='$BL'"

case "$CODENAME" in
    gts8p|gts8pwifi) ;;
    *)
        if [ "$MODEL" != "SM-X800" ] && [[ "$BL" != X800* ]]; then
            echo "ERROR: refusing to proceed; expected gts8p/gts8pwifi/SM-X800 (got codename='$CODENAME' model='$MODEL' bl='$BL')" >&2
            exit 1
        fi
        ;;
esac

mkdir -p "$OUT"
echo "== Saving backups to: $OUT"

# Resolve the UFS LUN that contains userdata (never hardcode sda).
UD_REAL="$("$ADB" shell 'readlink -f /dev/block/by-name/userdata' | tr -d '\r')"
UD_DISK="$(echo "$UD_REAL" | sed -E 's/[0-9]+$//')"
echo "Resolved userdata='$UD_REAL' parent LUN='$UD_DISK'"

# Pull critical boot partitions (read-only).
for part in boot vendor_boot dtbo vbmeta; do
    echo "== Backing up $part..."
    "$ADB" exec-out "dd if=/dev/block/by-name/$part bs=4M 2>/dev/null" > "$OUT/${part}-stock.img"
    if [ ! -s "$OUT/${part}-stock.img" ]; then
        echo "ERROR: backup of $part is empty!" >&2
        exit 1
    fi
done

# Pull binary GPT backup of the userdata LUN if sgdisk is present in TWRP.
if "$ADB" shell 'command -v sgdisk >/dev/null 2>&1'; then
    echo "== Backing up GPT from $UD_DISK..."
    "$ADB" shell "rm -f /tmp/gpt-backup.bin && sgdisk --backup=/tmp/gpt-backup.bin $UD_DISK"
    "$ADB" pull /tmp/gpt-backup.bin "$OUT/gpt-userdata-lun-backup.bin" >/dev/null
    "$ADB" shell "rm -f /tmp/gpt-backup.bin"
    "$ADB" shell "sgdisk -p $UD_DISK" | tr -d '\r' > "$OUT/gpt-userdata-lun-print.txt"
else
    echo "WARNING: sgdisk not found in TWRP; skipping binary GPT backup" >&2
fi

echo "== Collecting live hardware facts..."
"$ADB" shell 'cat /proc/iomem' | tr -d '\r' > "$OUT/iomem.txt"
"$ADB" shell 'cat /proc/partitions' | tr -d '\r' > "$OUT/partitions.txt"
"$ADB" shell 'ls -la /dev/block/by-name/' | tr -d '\r' > "$OUT/by-name.txt"
"$ADB" shell 'getprop' | tr -d '\r' > "$OUT/getprop.txt"
if "$ADB" shell 'test -r /sys/firmware/fdt'; then
    "$ADB" exec-out 'cat /sys/firmware/fdt' > "$OUT/stock-fdt.dtb"
fi

(
    cd "$OUT"
    sha256sum ./*.img ./*.bin ./*.dtb 2>/dev/null > SHA256SUMS || true
)

echo "== Done! Files saved in $OUT:"
ls -lh "$OUT"
echo ""
echo "Verify SHA256SUMS and keep this directory safe to restore One UI 7.0 anytime."
