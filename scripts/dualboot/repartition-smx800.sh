#!/sbin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# Split the Galaxy Tab S8+ (SM-X800, gts8pwifi) internal UFS userdata partition so macOS
# (`macosroot`) can coexist beside Android (`userdata`).
#
# Run INSIDE TWRP via ADB:
#   adb push repartition-smx800.sh /tmp/
#   adb shell sh /tmp/repartition-smx800.sh --android-gib 30             # dry-run (default)
#   adb shell sh /tmp/repartition-smx800.sh --android-gib 30 --execute   # performs split
#
# Safety rules:
#   - Dry-run by default; requires explicit --execute to modify the GPT.
#   - Resolves the userdata LUN dynamically (never hardcodes sda).
#   - Verifies entry 38 is `userdata` and entry 39 is empty (exits 0 cleanly if already `macosroot`).
#   - Preserves userdata's exact original Type GUID and Unique GUID.
#   - Uses 64-bit awk math (TWRP's mksh is 32-bit signed!) with 2 MiB (512 x 4096 B) alignment.
#   - Backs up the GPT before editing, rewrites both entries in ONE atomic sgdisk call, and
#     verifies readback. Only formats metadata + userdata when the kernel sees the new size.
#   - Never touches super, recovery, boot, vendor_boot, dtbo, vbmeta, EFS, persist, or modem.

set -eu

ANDROID_GIB=50
EXECUTE=0
BACKUP_PATH=/tmp/gpt-smx800-before-split.bin
ALIGN=512                 # 512 * 4096 = 2 MiB alignment
MIN_ANDROID_GIB=16
MIN_MACOS_GIB=40
MACOS_GUID=0FC63DAF-8483-4772-8E79-3D69D8477DE4

say() { echo "[smx800-split] $*"; }
die() { echo "[smx800-split] ERROR: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --android-gib)
            [ $# -ge 2 ] || die "--android-gib requires a number"
            ANDROID_GIB="$2"
            shift 2
            ;;
        --execute)
            EXECUTE=1
            shift
            ;;
        --help|-h)
            echo "Usage: sh repartition-smx800.sh [--android-gib N] [--execute]"
            exit 0
            ;;
        *)
            die "unknown argument: $1"
            ;;
    esac
done

case "$ANDROID_GIB" in
    ''|*[!0-9]*) die "--android-gib must be a positive integer (got '$ANDROID_GIB')" ;;
esac

# Verify device identity.
CODENAME="$(getprop ro.product.device 2>/dev/null || true)"
MODEL="$(getprop ro.boot.em.model 2>/dev/null || true)"
BL="$(getprop ro.bootloader 2>/dev/null || true)"
case "$CODENAME" in
    gts8p|gts8pwifi) ;;
    *)
        if [ "$MODEL" != "SM-X800" ]; then
            case "$BL" in
                X800*) say "em.model empty; X800 bootloader accepted" ;;
                *) die "expected gts8p/gts8pwifi/SM-X800 (got codename='$CODENAME' model='$MODEL' bl='$BL')" ;;
            esac
        fi
        ;;
esac

command -v sgdisk >/dev/null 2>&1 || die "sgdisk not found in this recovery"
command -v awk >/dev/null 2>&1 || die "awk not found in this recovery"
command -v blockdev >/dev/null 2>&1 || die "blockdev not found in this recovery"

UD_LINK="/dev/block/by-name/userdata"
[ -e "$UD_LINK" ] || die "$UD_LINK does not exist"
UD_REAL="$(readlink -f "$UD_LINK")"
[ -b "$UD_REAL" ] || die "$UD_REAL is not a block device"

# Extract parent disk and partition number dynamically (handles sda38, sdb38, etc.).
PART_NUM="$(echo "$UD_REAL" | sed -n 's/.*[^0-9]\([0-9][0-9]*\)$/\1/p')"
DISK="$(echo "$UD_REAL" | sed -n 's/^\(.*[^0-9]\)[0-9][0-9]*$/\1/p')"
[ -n "$DISK" ] && [ -n "$PART_NUM" ] || die "cannot parse LUN and partition number from '$UD_REAL'"
[ -b "$DISK" ] || die "resolved parent disk '$DISK' is not a block device"

NEXT_NUM=$((PART_NUM + 1))
SECTOR_SIZE="$(blockdev --getss "$DISK" 2>/dev/null || echo 0)"
[ "$SECTOR_SIZE" = "4096" ] || die "expected 4096-byte logical sectors on $DISK, got '$SECTOR_SIZE'"

INFO="$(sgdisk --info="$PART_NUM" "$DISK" 2>/dev/null)" || die "sgdisk --info=$PART_NUM failed"
UD_NAME="$(echo "$INFO" | sed -n "s/^Partition name: '\(.*\)'$/\1/p")"
UD_TYPE="$(echo "$INFO" | sed -n 's/^Partition GUID code: \([0-9A-Fa-f-]*\).*/\1/p')"
UD_UNIQUE="$(echo "$INFO" | sed -n 's/^Partition unique GUID: \([0-9A-Fa-f-]*\).*/\1/p')"
UD_FIRST="$(echo "$INFO" | sed -n 's/^First sector: \([0-9]*\).*/\1/p')"
UD_LAST="$(echo "$INFO" | sed -n 's/^Last sector: \([0-9]*\).*/\1/p')"

[ "$UD_NAME" = "userdata" ] || die "entry $PART_NUM on $DISK is '$UD_NAME', not userdata"
[ -n "$UD_TYPE" ] && [ -n "$UD_UNIQUE" ] || die "could not read GUIDs for userdata"
[ -n "$UD_FIRST" ] && [ -n "$UD_LAST" ] || die "could not read sector bounds for userdata"

INFO_NEXT="$(sgdisk --info="$NEXT_NUM" "$DISK" 2>/dev/null || true)"
NEXT_NAME="$(echo "$INFO_NEXT" | sed -n "s/^Partition name: '\(.*\)'$/\1/p")"
NEXT_TYPE="$(echo "$INFO_NEXT" | sed -n 's/^Partition GUID code: \([0-9A-Fa-f-]*\).*/\1/p')"
NEXT_FIRST="$(echo "$INFO_NEXT" | sed -n 's/^First sector: \([0-9]*\).*/\1/p')"
NEXT_LAST="$(echo "$INFO_NEXT" | sed -n 's/^Last sector: \([0-9]*\).*/\1/p')"

if [ -n "$NEXT_NAME" ]; then
    if [ "$NEXT_NAME" = "macosroot" ] && [ "$NEXT_TYPE" = "$MACOS_GUID" ]; then
        NEXT_GIB="$(awk -v f="$NEXT_FIRST" -v l="$NEXT_LAST" 'BEGIN { printf "%.1f", (l - f + 1) * 4096 / 1073741824 }')"
        MAX_DATA_GIB="$(awk -v f="$NEXT_FIRST" -v l="$NEXT_LAST" 'BEGIN { g = int((l - f + 1) * 4096 / 1073741824) - 22; print (g > 0 ? g : 0) }')"
        say "Already split: macosroot exists at entry $NEXT_NUM ($NEXT_FIRST..$NEXT_LAST, ${NEXT_GIB} GiB)."
        say "Nothing modified."
        say "board.toml [userdata]: first_lba = $NEXT_FIRST, last_lba = $NEXT_LAST"
        say "Max safe macos-roots.yml data_gib: $MAX_DATA_GIB"
        exit 0
    fi
    die "entry $NEXT_NUM already exists and is named '$NEXT_NAME' (type $NEXT_TYPE); refusing to overwrite"
fi

# 64-bit safe arithmetic via awk.
PLAN="$(awk -v first="$UD_FIRST" -v last="$UD_LAST" -v agib="$ANDROID_GIB" \
    -v align="$ALIGN" -v min_a="$MIN_ANDROID_GIB" -v min_m="$MIN_MACOS_GIB" 'BEGIN {
        if (agib < min_a) exit 2
        total = last - first + 1
        want_android = int((agib * 1073741824) / 4096)
        android = int(want_android / align) * align
        if (android < align || android >= total) exit 3
        ud_new_last = first + android - 1
        mr_first = ud_new_last + 1
        macos = last - mr_first + 1
        macos_gib = (macos * 4096) / 1073741824
        android_gib = (android * 4096) / 1073741824
        if (mr_first % align != 0) exit 4
        if (macos_gib < min_m) exit 5
        max_data = int(macos_gib) - 22
        printf "%d %d %d %d %.2f %.2f %d\n", ud_new_last, mr_first, android, macos, android_gib, macos_gib, max_data
    }')" || {
    rc=$?
    case "$rc" in
        2) die "--android-gib must be >= $MIN_ANDROID_GIB" ;;
        5) die "resulting macosroot would be smaller than ${MIN_MACOS_GIB} GiB; lower --android-gib" ;;
        *) die "failed to compute split plan (code $rc)" ;;
    esac
}

set -- $PLAN
UD_NEW_LAST=$1
MR_FIRST=$2
ANDROID_SECTORS=$3
MACOS_SECTORS=$4
ANDROID_ACTUAL_GIB=$5
MACOS_ACTUAL_GIB=$6
MAX_DATA_GIB=$7

say "Target LUN: $DISK (userdata=entry $PART_NUM, macosroot=entry $NEXT_NUM)"
say "Current userdata: $UD_FIRST..$UD_LAST ($(awk -v f="$UD_FIRST" -v l="$UD_LAST" 'BEGIN { printf "%.2f", (l-f+1)*4096/1073741824 }') GiB)"
say "Planned split:"
say "  userdata  (entry $PART_NUM): $UD_FIRST..$UD_NEW_LAST (${ANDROID_ACTUAL_GIB} GiB, Type=$UD_TYPE)"
say "  macosroot (entry $NEXT_NUM): $MR_FIRST..$UD_LAST (${MACOS_ACTUAL_GIB} GiB, Type=$MACOS_GUID)"
say "Suggested macos-roots.yml data_gib: <= $MAX_DATA_GIB (128 GB presets: 32 for 50 GiB Android, 20 for 60 GiB Android, 48 for 30 GiB Android)"
say "board.toml [userdata] values for macosroot:"
say "  first_lba = $MR_FIRST"
say "  last_lba  = $UD_LAST"

if [ "$EXECUTE" -ne 1 ]; then
    say "DRY RUN ONLY — nothing written. Re-run with --execute to apply (WIPES ANDROID DATA)."
    exit 0
fi

# Back up the GPT before making any change.
rm -f "$BACKUP_PATH"
sgdisk --backup="$BACKUP_PATH" "$DISK" >/dev/null 2>&1 || die "GPT backup failed"
[ -s "$BACKUP_PATH" ] || die "GPT backup file is empty"
say "GPT backed up to $BACKUP_PATH (pull via 'adb pull $BACKUP_PATH' before rebooting!)"

# Single atomic sgdisk write: userdata is never missing on disk.
say "Rewriting entries $PART_NUM (userdata) and $NEXT_NUM (macosroot)..."
sgdisk \
    --delete="$PART_NUM" \
    --new="$PART_NUM:$UD_FIRST:$UD_NEW_LAST" \
    --typecode="$PART_NUM:$UD_TYPE" \
    --partition-guid="$PART_NUM:$UD_UNIQUE" \
    --change-name="$PART_NUM:userdata" \
    --new="$NEXT_NUM:$MR_FIRST:$UD_LAST" \
    --typecode="$NEXT_NUM:$MACOS_GUID" \
    --change-name="$NEXT_NUM:macosroot" \
    "$DISK" >/dev/null 2>&1 || {
        say "sgdisk failed! Restore with: sgdisk --load-backup=$BACKUP_PATH $DISK"
        exit 1
    }
sync

# Verify readback.
CHK_UD="$(sgdisk --info="$PART_NUM" "$DISK" 2>/dev/null)"
CHK_MR="$(sgdisk --info="$NEXT_NUM" "$DISK" 2>/dev/null)"
[ "$(echo "$CHK_UD" | sed -n 's/^Last sector: \([0-9]*\).*/\1/p')" = "$UD_NEW_LAST" ] || die "userdata size readback mismatch; restore $BACKUP_PATH"
[ "$(echo "$CHK_MR" | sed -n "s/^Partition name: '\(.*\)'$/\1/p")" = "macosroot" ] || die "macosroot name readback mismatch; restore $BACKUP_PATH"
[ "$(echo "$CHK_MR" | sed -n 's/^First sector: \([0-9]*\).*/\1/p')" = "$MR_FIRST" ] || die "macosroot start readback mismatch; restore $BACKUP_PATH"
say "GPT readback verified."

# Unmount userdata/metadata and re-read partition table.
umount_node() {
    node="$1"
    real="$(readlink -f "$node" 2>/dev/null)" || real="$node"
    while read -r dev mnt _rest; do
        case "$dev" in
            "$node"|"$real") umount "$mnt" 2>/dev/null || umount -f "$mnt" 2>/dev/null || true ;;
        esac
    done < /proc/mounts
}

umount_node "$UD_LINK"
MD_LINK="/dev/block/by-name/metadata"
[ -e "$MD_LINK" ] && umount_node "$MD_LINK"

blockdev --rereadpt "$DISK" >/dev/null 2>&1 || true
sleep 1

EXPECTED_BYTES="$(awk -v s="$ANDROID_SECTORS" 'BEGIN { printf "%.0f", s * 4096 }')"
ACTUAL_BYTES="$(blockdev --getsize64 "$UD_LINK" 2>/dev/null || echo 0)"
if [ "$ACTUAL_BYTES" != "$EXPECTED_BYTES" ]; then
    say "GPT is written, but the running kernel still caches the old userdata size."
    say "Finish Android data recreation in TWRP:"
    say "  1. Reboot -> Recovery"
    say "  2. Wipe -> Format Data"
    exit 0
fi

if [ -e "$MD_LINK" ] && command -v mke2fs >/dev/null 2>&1; then
    say "Formatting metadata (ext4) so Android regenerates fresh encryption keys..."
    mke2fs -t ext4 -F -q "$MD_LINK" || say "WARNING: could not format metadata; run Wipe -> Format Data in TWRP"
fi

if command -v make_f2fs >/dev/null 2>&1; then
    say "Formatting userdata (f2fs)..."
    make_f2fs -g android "$UD_LINK" >/dev/null 2>&1 || say "WARNING: make_f2fs failed; run Wipe -> Format Data in TWRP"
elif command -v mkfs.f2fs >/dev/null 2>&1; then
    say "Formatting userdata (f2fs)..."
    mkfs.f2fs -f "$UD_LINK" >/dev/null 2>&1 || say "WARNING: mkfs.f2fs failed; run Wipe -> Format Data in TWRP"
else
    say "No f2fs formatter found; run Wipe -> Format Data in TWRP before booting Android."
fi
sync

say "Done! Remember to pull $BACKUP_PATH to your PC before rebooting."
