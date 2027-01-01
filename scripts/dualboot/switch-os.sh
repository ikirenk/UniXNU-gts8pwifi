#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# Safely swap the Galaxy Tab S8+ (SM-X800) `boot` partition between Android and macOS.
# Run in TWRP or rooted One UI 7.0 (`su -c sh switch-os.sh <boot.img> [--reboot]`).
#
# Never touches vbmeta, super, recovery, or userdata.
# Always verifies ANDROID! magic, partition size bound, and full readback SHA-256 before rebooting.

set -eu

BOOT_PART=/dev/block/by-name/boot
MAX_BYTES=100663296   # 96 MiB (SM-X800 sda25 boot partition)
REBOOT=0

die() { echo "[switch-os] ERROR: $*" >&2; exit 1; }

[ $# -ge 1 ] || die "Usage: switch-os.sh <path-to-boot.img> [--reboot]"
IMG="$1"
shift
while [ $# -gt 0 ]; do
    case "$1" in
        --reboot) REBOOT=1; shift ;;
        *) die "unknown option: $1" ;;
    esac
done

[ -f "$IMG" ] || die "image not found: $IMG"
[ -e "$BOOT_PART" ] || die "boot partition not found: $BOOT_PART"

# Verify ANDROID! magic (8 bytes: 41 4e 44 52 4f 49 44 21).
MAGIC="$(dd if="$IMG" bs=1 count=8 2>/dev/null || true)"
[ "$MAGIC" = "ANDROID!" ] || die "image does not start with ANDROID! boot header magic"

IMG_BYTES="$(wc -c < "$IMG" | tr -d ' ')"
PART_BYTES="$(blockdev --getsize64 "$BOOT_PART" 2>/dev/null || echo 0)"
[ "$PART_BYTES" -gt 0 ] || die "cannot determine size of $BOOT_PART"
[ "$IMG_BYTES" -gt 0 ] && [ "$IMG_BYTES" -le "$PART_BYTES" ] || die "image size ($IMG_BYTES) exceeds $BOOT_PART ($PART_BYTES)"
[ "$IMG_BYTES" -le "$MAX_BYTES" ] || die "image size ($IMG_BYTES) exceeds expected SM-X800 96 MiB limit ($MAX_BYTES)"

command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found"

SRC_SHA="$(sha256sum "$IMG" | awk '{print $1}')"
echo "[switch-os] Writing $IMG ($IMG_BYTES bytes, sha256=$SRC_SHA) -> $BOOT_PART"
dd if="$IMG" of="$BOOT_PART" bs=4096 conv=fsync 2>/dev/null
sync

# Read back exact image bytes using 4K blocks + exact byte trim (fast, no large temp file).
BLOCKS=$(( (IMG_BYTES + 4095) / 4096 ))
DST_SHA="$(dd if="$BOOT_PART" bs=4096 count="$BLOCKS" 2>/dev/null | head -c "$IMG_BYTES" | sha256sum | awk '{print $1}')"

[ "$SRC_SHA" = "$DST_SHA" ] || die "READBACK MISMATCH! src=$SRC_SHA dst=$DST_SHA — DO NOT REBOOT; re-flash a valid boot.img!"
echo "[switch-os] Verified OK (sha256 matches)."

if [ "$REBOOT" -eq 1 ]; then
    echo "[switch-os] Rebooting..."
    sync
    reboot
fi
