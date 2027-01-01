#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause-Patent
# Restore the Galaxy Tab S8+ (SM-X800, gts8pwifi) original GPT partition table
# (removing `macosroot` and restoring full-size `userdata`) and optionally `boot-stock.img`.
#
# Run on your Linux PC while the tablet is connected in TWRP over ADB:
#   bash scripts/dualboot/restore-partition-table.sh <backup-dir>              # dry-run (default)
#   bash scripts/dualboot/restore-partition-table.sh <backup-dir> --execute    # restore GPT + boot
#   bash scripts/dualboot/restore-partition-table.sh <backup-dir> --no-boot --execute
#
# WARNING: Restoring the original partition table destroys `macosroot` AND requires
# recreating Android's `userdata` + `metadata` (wipes Android user data).
# NEVER touches vbmeta, super, recovery, efs, sec_efs, or persist.
set -euo pipefail

ADB="${ADB:-adb}"
BACKUP_DIR=""
RESTORE_BOOT=1
EXECUTE=0

die() { echo "[smx800-restore] ERROR: $*" >&2; exit 1; }
say() { echo "[smx800-restore] $*"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --no-boot) RESTORE_BOOT=0; shift ;;
        --execute) EXECUTE=1; shift ;;
        --help|-h)
            echo "Usage: bash restore-partition-table.sh <backup-dir> [--no-boot] [--execute]"
            exit 0
            ;;
        -*) die "unknown option: $1" ;;
        *)
            [ -z "$BACKUP_DIR" ] || die "unexpected extra argument: $1"
            BACKUP_DIR="$1"
            shift
            ;;
    esac
done

[ -n "$BACKUP_DIR" ] || die "Usage: bash restore-partition-table.sh <backup-dir> [--no-boot] [--execute]"
[ -d "$BACKUP_DIR" ] || die "backup directory not found: $BACKUP_DIR"

command -v "$ADB" >/dev/null 2>&1 || die "adb not found in PATH"
command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found in PATH"

META="$BACKUP_DIR/backup-meta.env"
GPT_BIN="$BACKUP_DIR/gpt-userdata-lun-backup.bin"
BOOT_IMG="$BACKUP_DIR/boot-stock.img"
SUMS="$BACKUP_DIR/SHA256SUMS"

[ -f "$META" ] || die "missing $META"
[ -s "$GPT_BIN" ] || die "missing or empty $GPT_BIN"
[ -f "$SUMS" ] || die "missing $SUMS"
if [ "$RESTORE_BOOT" -eq 1 ]; then
    [ -s "$BOOT_IMG" ] || die "missing or empty $BOOT_IMG (pass --no-boot to skip restoring boot)"
fi

# shellcheck source=/dev/null
source "$META"
for var in DISK_GUID UD_PART_NUM UD_FIRST UD_LAST SECTOR_SIZE GPT_BACKUP_SHA256; do
    [ -n "${!var:-}" ] || die "backup-meta.env missing required variable '$var'"
done
if [ "$RESTORE_BOOT" -eq 1 ]; then
    [ -n "${BOOT_SHA256:-}" ] || die "backup-meta.env missing BOOT_SHA256"
fi

say "Verifying local backup checksums..."
(
    cd "$BACKUP_DIR"
    grep -E '(backup-meta\.env|gpt-userdata-lun-backup\.bin)$' SHA256SUMS | sha256sum -c -
    if [ "$RESTORE_BOOT" -eq 1 ]; then
        grep -E 'boot-stock\.img$' SHA256SUMS | sha256sum -c -
    fi
) || die "local backup checksum verification FAILED!"

ACTUAL_GPT_SHA="$(sha256sum "$GPT_BIN" | awk '{print $1}')"
[ "$ACTUAL_GPT_SHA" = "$GPT_BACKUP_SHA256" ] || die "GPT backup SHA-256 does not match backup-meta.env"
if [ "$RESTORE_BOOT" -eq 1 ]; then
    ACTUAL_BOOT_SHA="$(sha256sum "$BOOT_IMG" | awk '{print $1}')"
    [ "$ACTUAL_BOOT_SHA" = "$BOOT_SHA256" ] || die "boot-stock.img SHA-256 does not match backup-meta.env"
fi

say "Checking ADB device in TWRP..."
"$ADB" get-state >/dev/null 2>&1 || die "no ADB device connected (boot into TWRP first)"

CODENAME="$("$ADB" shell 'getprop ro.product.device' | tr -d '\r')"
MODEL="$("$ADB" shell 'getprop ro.boot.em.model' | tr -d '\r')"
BL="$("$ADB" shell 'getprop ro.bootloader' | tr -d '\r')"
case "$CODENAME" in
    gts8p|gts8pwifi) ;;
    *)
        if [ "$MODEL" != "SM-X800" ] && [[ "$BL" != X800* ]]; then
            die "expected gts8p/gts8pwifi/SM-X800 (got codename='$CODENAME' model='$MODEL' bl='$BL')"
        fi
        ;;
esac

"$ADB" shell 'command -v sgdisk >/dev/null 2>&1' || die "sgdisk not found in TWRP"
"$ADB" shell 'command -v sha256sum >/dev/null 2>&1' || die "sha256sum not found in TWRP"
"$ADB" shell 'command -v blockdev >/dev/null 2>&1' || die "blockdev not found in TWRP"

UD_REAL="$("$ADB" shell 'readlink -f /dev/block/by-name/userdata' | tr -d '\r')"
DISK="$(echo "$UD_REAL" | sed -E 's/[0-9]+$//')"
CUR_GUID="$("$ADB" shell "sgdisk --print $DISK" | tr -d '\r' | sed -n 's/^Disk identifier (GUID): //p' | head -n 1)"
[ -n "$CUR_GUID" ] || die "could not read live Disk identifier (GUID) from $DISK"
[ "$CUR_GUID" = "$DISK_GUID" ] || die "Disk GUID mismatch! live='$CUR_GUID' backup='$DISK_GUID' — refusing to write!"

NEXT_NUM=$((UD_PART_NUM + 1))
ORIG_GIB="$(awk -v f="$UD_FIRST" -v l="$UD_LAST" -v s="$SECTOR_SIZE" 'BEGIN { printf "%.2f", (l - f + 1) * s / 1073741824 }')"

say "Verified target: $CODENAME ($MODEL) disk=$DISK GUID=$CUR_GUID"
say "Current GPT tail:"
"$ADB" shell "sgdisk --info=$UD_PART_NUM $DISK; sgdisk --info=$NEXT_NUM $DISK 2>/dev/null || true" | tr -d '\r' | sed 's/^/  /'
say "Restore plan:"
say "  - Restore GPT on $DISK from $GPT_BIN (userdata entry $UD_PART_NUM -> $UD_FIRST..$UD_LAST, ${ORIG_GIB} GiB; removes macosroot)"
if [ "$RESTORE_BOOT" -eq 1 ]; then
    say "  - Restore boot-stock.img -> /dev/block/by-name/boot (sha256=$BOOT_SHA256)"
else
    say "  - Skip boot partition (--no-boot)"
fi
say "  - Never touches: vbmeta, super, recovery, efs, sec_efs, persist"

if [ "$EXECUTE" -ne 1 ]; then
    say "DRY RUN ONLY — nothing written. Re-run with --execute to restore (WIPES macosroot & Android userdata)."
    exit 0
fi

# 1. Restore boot first while current table is still valid.
if [ "$RESTORE_BOOT" -eq 1 ]; then
    say "Pushing boot-stock.img to /tmp/..."
    "$ADB" push "$BOOT_IMG" /tmp/boot-stock.img >/dev/null
    REMOTE_BOOT_SHA="$("$ADB" shell 'sha256sum /tmp/boot-stock.img' | tr -d '\r' | awk '{print $1}')"
    [ "$REMOTE_BOOT_SHA" = "$BOOT_SHA256" ] || { "$ADB" shell 'rm -f /tmp/boot-stock.img'; die "remote boot-stock.img SHA-256 mismatch!"; }

    BOOT_BYTES="$(wc -c < "$BOOT_IMG" | tr -d ' ')"
    BOOT_BLOCKS=$(( (BOOT_BYTES + 4095) / 4096 ))
    say "Writing /dev/block/by-name/boot ($BOOT_BYTES bytes)..."
    "$ADB" shell "dd if=/tmp/boot-stock.img of=/dev/block/by-name/boot bs=4096 conv=fsync && sync"
    RB_SHA="$("$ADB" shell "dd if=/dev/block/by-name/boot bs=4096 count=$BOOT_BLOCKS 2>/dev/null | head -c $BOOT_BYTES | sha256sum" | tr -d '\r' | awk '{print $1}')"
    "$ADB" shell 'rm -f /tmp/boot-stock.img'
    [ "$RB_SHA" = "$BOOT_SHA256" ] || die "boot readback SHA-256 mismatch! src=$BOOT_SHA256 dst=$RB_SHA"
    say "boot-stock.img restored and verified."
fi

# 2. Push and restore original GPT binary backup.
say "Pushing GPT backup to /tmp/gpt-restore.bin..."
"$ADB" push "$GPT_BIN" /tmp/gpt-restore.bin >/dev/null
REMOTE_GPT_SHA="$("$ADB" shell 'sha256sum /tmp/gpt-restore.bin' | tr -d '\r' | awk '{print $1}')"
[ "$REMOTE_GPT_SHA" = "$GPT_BACKUP_SHA256" ] || { "$ADB" shell 'rm -f /tmp/gpt-restore.bin'; die "remote GPT backup SHA-256 mismatch!"; }

say "Unmounting userdata/macosroot/metadata..."
"$ADB" shell '
for name in userdata macosroot metadata; do
    node="/dev/block/by-name/$name"
    [ -e "$node" ] || continue
    real="$(readlink -f "$node" 2>/dev/null || echo "$node")"
    while read -r dev mnt _rest; do
        case "$dev" in
            "$node"|"$real") umount "$mnt" 2>/dev/null || umount -f "$mnt" 2>/dev/null || true ;;
        esac
    done < /proc/mounts
done
'

say "Restoring GPT on $DISK..."
"$ADB" shell "sgdisk --load-backup=/tmp/gpt-restore.bin $DISK && sync"
"$ADB" shell 'rm -f /tmp/gpt-restore.bin'

# 3. Verify restored GPT entries.
CHK_UD="$("$ADB" shell "sgdisk --info=$UD_PART_NUM $DISK" | tr -d '\r')"
NEW_FIRST="$(echo "$CHK_UD" | sed -n 's/^First sector: \([0-9]*\).*/\1/p' | head -n 1)"
NEW_LAST="$(echo "$CHK_UD" | sed -n 's/^Last sector: \([0-9]*\).*/\1/p' | head -n 1)"
NEW_NAME="$(echo "$CHK_UD" | sed -n "s/^Partition name: '\(.*\)'\$/\1/p" | head -n 1)"
CHK_NEXT="$("$ADB" shell "sgdisk --info=$NEXT_NUM $DISK 2>/dev/null || true" | tr -d '\r')"
NEXT_NAME="$(echo "$CHK_NEXT" | sed -n "s/^Partition name: '\(.*\)'\$/\1/p" | head -n 1)"

[ "$NEW_NAME" = "userdata" ] && [ "$NEW_FIRST" = "$UD_FIRST" ] && [ "$NEW_LAST" = "$UD_LAST" ] || \
    die "GPT readback mismatch! Got name='$NEW_NAME' range='$NEW_FIRST..$NEW_LAST' expected 'userdata' '$UD_FIRST..$UD_LAST'"
[ -z "$NEXT_NAME" ] || die "entry $NEXT_NUM still present ('$NEXT_NAME') after GPT restore!"
say "GPT readback verified: userdata restored to $NEW_FIRST..$NEW_LAST (${ORIG_GIB} GiB), entry $NEXT_NUM removed."

# 4. Re-read partition table and format metadata + userdata only if kernel sees full new size.
EXPECTED_BYTES="$(awk -v f="$UD_FIRST" -v l="$UD_LAST" -v s="$SECTOR_SIZE" 'BEGIN { printf "%.0f", (l - f + 1) * s }')"
"$ADB" shell "blockdev --rereadpt $DISK >/dev/null 2>&1 || true; sleep 1"
ACTUAL_BYTES="$("$ADB" shell 'blockdev --getsize64 /dev/block/by-name/userdata 2>/dev/null || echo 0' | tr -d '\r')"

if [ "$ACTUAL_BYTES" != "$EXPECTED_BYTES" ]; then
    say "GPT is restored, but the running kernel still caches the old userdata size."
    say "Finish in TWRP:"
    say "  1. Reboot -> Recovery"
    say "  2. Wipe -> Format Data"
    say "Then reboot into full-size One UI 7.0."
    exit 0
fi

say "Recreating metadata (ext4) and userdata (f2fs) for clean One UI 7.0 boot..."
"$ADB" shell '
if [ -e /dev/block/by-name/metadata ] && command -v mke2fs >/dev/null 2>&1; then
    mke2fs -t ext4 -F -q /dev/block/by-name/metadata || echo "WARNING: metadata format failed; run Wipe -> Format Data in TWRP"
fi
if command -v make_f2fs >/dev/null 2>&1; then
    make_f2fs -g android /dev/block/by-name/userdata >/dev/null 2>&1 || echo "WARNING: make_f2fs failed; run Wipe -> Format Data in TWRP"
elif command -v mkfs.f2fs >/dev/null 2>&1; then
    mkfs.f2fs -f /dev/block/by-name/userdata >/dev/null 2>&1 || echo "WARNING: mkfs.f2fs failed; run Wipe -> Format Data in TWRP"
else
    echo "WARNING: no f2fs formatter found; run Wipe -> Format Data in TWRP"
fi
sync
'

say "Done! Original 128 GB partition table restored. Reboot to One UI 7.0 (or Recovery -> Format Data if any warning appeared)."
