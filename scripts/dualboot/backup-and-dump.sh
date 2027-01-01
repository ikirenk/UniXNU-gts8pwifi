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
command -v sha256sum >/dev/null 2>&1 || { echo "ERROR: sha256sum not found in PATH" >&2; exit 1; }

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
UD_PART_NUM="$(echo "$UD_REAL" | sed -n 's/.*[^0-9]\([0-9][0-9]*\)$/\1/p')"
UD_DISK="$(echo "$UD_REAL" | sed -n 's/^\(.*[^0-9]\)[0-9][0-9]*$/\1/p')"
if [ -z "$UD_DISK" ] || [ -z "$UD_PART_NUM" ]; then
    echo "ERROR: cannot parse LUN and partition number from '$UD_REAL'" >&2
    exit 1
fi
SECTOR_SIZE="$("$ADB" shell "blockdev --getss $UD_DISK" | tr -d '\r')"
echo "Resolved userdata='$UD_REAL' (LUN='$UD_DISK', entry=$UD_PART_NUM, sector=${SECTOR_SIZE}B)"

# Require sgdisk so we always get a complete, rollback-ready binary GPT backup.
if ! "$ADB" shell 'command -v sgdisk >/dev/null 2>&1'; then
    echo "ERROR: sgdisk not found in TWRP; cannot create a rollback-ready GPT backup" >&2
    exit 1
fi

echo "== Backing up GPT from $UD_DISK..."
"$ADB" shell "rm -f /tmp/gpt-backup.bin && sgdisk --backup=/tmp/gpt-backup.bin $UD_DISK"
"$ADB" pull /tmp/gpt-backup.bin "$OUT/gpt-userdata-lun-backup.bin" >/dev/null
"$ADB" shell "rm -f /tmp/gpt-backup.bin"
if [ ! -s "$OUT/gpt-userdata-lun-backup.bin" ]; then
    echo "ERROR: binary GPT backup is empty!" >&2
    exit 1
fi
"$ADB" shell "sgdisk --print $UD_DISK" | tr -d '\r' > "$OUT/gpt-userdata-lun-print.txt"
"$ADB" shell "sgdisk --info=$UD_PART_NUM $UD_DISK" | tr -d '\r' > "$OUT/gpt-userdata-info.txt"

DISK_GUID="$(sed -n 's/^Disk identifier (GUID): //p' "$OUT/gpt-userdata-lun-print.txt" | head -n 1)"
UD_TYPE="$(sed -n 's/^Partition GUID code: \([0-9A-Fa-f-]*\).*/\1/p' "$OUT/gpt-userdata-info.txt" | head -n 1)"
UD_UNIQUE="$(sed -n 's/^Partition unique GUID: \([0-9A-Fa-f-]*\).*/\1/p' "$OUT/gpt-userdata-info.txt" | head -n 1)"
UD_FIRST="$(sed -n 's/^First sector: \([0-9]*\).*/\1/p' "$OUT/gpt-userdata-info.txt" | head -n 1)"
UD_LAST="$(sed -n 's/^Last sector: \([0-9]*\).*/\1/p' "$OUT/gpt-userdata-info.txt" | head -n 1)"

if [ -z "$DISK_GUID" ] || [ -z "$UD_TYPE" ] || [ -z "$UD_UNIQUE" ] || [ -z "$UD_FIRST" ] || [ -z "$UD_LAST" ]; then
    echo "ERROR: incomplete GPT metadata extracted from $UD_DISK entry $UD_PART_NUM" >&2
    exit 1
fi

# Pull required boot & recovery partitions (read-only).
for part in boot vendor_boot recovery dtbo vbmeta; do
    echo "== Backing up $part..."
    "$ADB" exec-out "dd if=/dev/block/by-name/$part bs=4M 2>/dev/null" > "$OUT/${part}-stock.img"
    if [ ! -s "$OUT/${part}-stock.img" ]; then
        echo "ERROR: backup of $part is empty!" >&2
        exit 1
    fi
done

# Pull calibration/identity partitions as read-only insurance (NEVER restored automatically).
for part in efs sec_efs persist; do
    if "$ADB" shell "test -e /dev/block/by-name/$part"; then
        echo "== Backing up $part (read-only insurance)..."
        "$ADB" exec-out "dd if=/dev/block/by-name/$part bs=4M 2>/dev/null" > "$OUT/${part}-backup.img"
        if [ ! -s "$OUT/${part}-backup.img" ]; then
            echo "WARNING: backup of $part was empty; removing placeholder" >&2
            rm -f "$OUT/${part}-backup.img"
        fi
    else
        echo "WARNING: optional partition '$part' not present; skipping" >&2
    fi
done

echo "== Collecting live hardware facts..."
"$ADB" shell 'cat /proc/iomem' | tr -d '\r' > "$OUT/iomem.txt"
"$ADB" shell 'cat /proc/partitions' | tr -d '\r' > "$OUT/partitions.txt"
"$ADB" shell 'ls -la /dev/block/by-name/' | tr -d '\r' > "$OUT/by-name.txt"
"$ADB" shell 'getprop' | tr -d '\r' > "$OUT/getprop.txt"
if "$ADB" shell 'test -r /sys/firmware/fdt'; then
    "$ADB" exec-out 'cat /sys/firmware/fdt' > "$OUT/stock-fdt.dtb"
fi

BOOT_SHA256="$(sha256sum "$OUT/boot-stock.img" | awk '{print $1}')"
GPT_BACKUP_SHA256="$(sha256sum "$OUT/gpt-userdata-lun-backup.bin" | awk '{print $1}')"

cat > "$OUT/backup-meta.env" <<EOF
DEVICE_CODENAME=$CODENAME
DEVICE_MODEL=$MODEL
BOOTLOADER=$BL
DISK_GUID=$DISK_GUID
UD_PART_NUM=$UD_PART_NUM
UD_FIRST=$UD_FIRST
UD_LAST=$UD_LAST
UD_TYPE=$UD_TYPE
UD_UNIQUE=$UD_UNIQUE
SECTOR_SIZE=$SECTOR_SIZE
BOOT_SHA256=$BOOT_SHA256
GPT_BACKUP_SHA256=$GPT_BACKUP_SHA256
EOF

(
    cd "$OUT"
    sha256sum backup-meta.env ./*.img ./*.bin ./*.dtb 2>/dev/null > SHA256SUMS
)

echo "== Done! Verified backup saved in $OUT:"
ls -lh "$OUT"
echo ""
echo "Keep this entire directory safe. To roll back the partition table later:"
echo "  bash scripts/dualboot/restore-partition-table.sh \"$OUT\"             # dry-run"
echo "  bash scripts/dualboot/restore-partition-table.sh \"$OUT\" --execute   # restore"
