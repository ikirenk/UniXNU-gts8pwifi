# Samsung Galaxy Tab S8+ Wi-Fi (`SM-X800`, `gts8pwifi`) — Installation & Build Guide

This is a complete step-by-step guide to building, flashing, dual-booting, tuning, and rolling back **macOS 27.3 (`26C5035r`)** alongside **One UI 7.0** on the **Samsung Galaxy Tab S8+ Wi-Fi (`SM-X800`, `gts8pwifi`, 128 GB / 8 GiB RAM)**.

> [!WARNING]
> **Read before you start:**
> - **SM-X800 (Wi-Fi) ONLY.** Do **not** flash `gts8pwifi` TWRP, DTBs, or boot images on cellular models (`SM-X806` / `SM-X808U`) or non-Plus models (`SM-X700` / `SM-X900`).
> - **Stay on One UI 7.0 (bootloader binary `<= 9`).** Do **not** update to One UI 8 — Samsung removed OEM unlocking on One UI 8 tablets.
> - **Knox (`0x1`) is permanently tripped** when you unlock the bootloader.
> - **Data loss:** Both unlocking the bootloader and splitting `userdata` erase Android user data. Back up your notes/files first.
> - **Realistic performance:** XNU ARM64 can only use **~4.5 GiB** of contiguous DRAM on this 8 GiB tablet, so macOS is experimental and best for one lightweight app at a time. See [README.md](README.md) for current status and legal rules.

---

## Host Requirements (Linux)

Install these tools on your Linux PC and make sure you have **~60 GiB free** in your working directory:

- `adb` (`android-tools`)
- `odin4` ([Llucs/odin4](https://github.com/Llucs/odin4) or Samsung Odin on Windows)
- `dtc` (device-tree compiler)
- `mtools` (`mformat`, `mcopy`)
- `python3` (3.11+)
- `openssl`, `zstd`, `xz` / `lzma`
- `git` and a GitHub account (public fork for free `macos-26` Actions runners)

---

## Step 1: Unlock Bootloader & Flash TWRP

1. Download the **exact matching One UI 7.0 stock firmware** for your CSC (e.g., via Frija/SamFW) so you can always restore via Odin.
2. Back up all Android data, then enable **Developer Options → OEM unlocking**.
3. Power off, hold **Volume Up + Volume Down** while plugging in USB to enter Download Mode, then **long-press Volume Up** to unlock the bootloader (this factory-resets the tablet).
4. Fork this repository on GitHub and run **`.github/workflows/twrp-gts8p.yml`** (no secrets needed). Download the release/artifact containing:
   - `twrp-gts8p-SM-X800.tar`
   - `vbmeta_disabled.tar` (AVB disabled, `--flags 3`)
   - `SHA256SUMS` (verify with `sha256sum -c SHA256SUMS`)
5. Boot into Download Mode and run a **check-only dry run** first:
   ```bash
   odin4 --check-only -a twrp-gts8p-SM-X800.tar -u vbmeta_disabled.tar
   ```
   Confirm the PIT loads cleanly and validation succeeds, then flash **without auto-reboot**:
   ```bash
   odin4 -a twrp-gts8p-SM-X800.tar -u vbmeta_disabled.tar --no-reboot
   ```
6. Hold **Power + Volume Down** (~7 s) to exit Download Mode, then immediately hold **Power + Volume Up** while connected over USB to boot **straight into TWRP**.

> [!NOTE]
> **One UI 7.0 overwrites TWRP on normal Android boot** via `/vendor/recovery-from-boot.p`, `/vendor/bin/install-recovery.sh`, and `/vendor/etc/init/vendor_flash_recovery.rc`. Whenever you boot Android and later want TWRP back, reflash `twrp-gts8p-SM-X800.tar` only (`odin4 -a twrp-gts8p-SM-X800.tar --no-reboot`; `vbmeta` stays disabled).

---

## Step 2: Mandatory Read-Only Stock Backup

While connected in TWRP over USB, run the read-only backup collector:

```bash
bash scripts/dualboot/backup-and-dump.sh /path/to/smx800-backup
sha256sum -c /path/to/smx800-backup/SHA256SUMS
```

This writes **nothing** to flash and saves:
- `boot-stock.img`, `vendor_boot-stock.img`, `recovery-stock.img`, `dtbo-stock.img`, `vbmeta-stock.img`
- Insurance copies of `efs`, `sec_efs`, `persist` (keep private — **never upload these**)
- `gpt-userdata-lun-backup.bin`, `backup-meta.env`, `iomem.txt`, `partitions.txt`, `by-name.txt`, `getprop.txt`, and `stock-fdt.dtb`

Store `/path/to/smx800-backup/` safely on your PC.

---

## Step 3: Optional Stage 0 UEFI Test (Before Touching `userdata`)

Before repartitioning, you can safely test UEFI display initialization on `boot` (`sda25`) without touching Android's data:

1. Build the Silicium UEFI firmware (`gts8pwifiPkg`) and pack a Stage 0 image with `--ramdisk none`:
   ```bash
   python3 ../UniXNU/unixnu bootimg -D . --uefi ../uefi-sheng --os macos-27 \
     --target DEBUG --fd ../uefi-sheng/Build/gts8pwifiPkg/DEBUG_CLANGPDB/FV/SILICIUM_UEFI.fd \
     --dtb ../UniXNU/out/gts8pwifi-dtb/gts8pwifi.dtb --ramdisk none \
     -o gts8pwifi-stage0-uefi-boot.img
   ```
2. Flash it via `switch-os.sh` from TWRP and verify you see the Silicium splash + `"Failed to find an operating system"` on the `2800×1752` AMOLED screen.
3. Flash `boot-stock.img` back with `switch-os.sh` when done.

---

## Step 4: Dual-Boot GPT Split (`userdata` → `userdata` + `macosroot`)

The SM-X800 has **no A/B slots**. Dual-boot splits `userdata` (`sda38`, ~105.5 GiB on 128 GB models) into:
- `sda38` `userdata` (**50.00 GiB** default) — Android One UI 7.0
- `sda39` `macosroot` (**~55.47 GiB** default) — macOS (`SHNGROOT` v2 + APFS Data + log/firmware tail), **also directly reusable later for Linux dual-boot** without repartitioning again

Run from TWRP (dry-run first):

```bash
adb push scripts/dualboot/repartition-smx800.sh /tmp/
adb shell sh /tmp/repartition-smx800.sh --android-gib 50             # dry-run
adb shell sh /tmp/repartition-smx800.sh --android-gib 50 --execute   # applies split
adb pull /tmp/gpt-smx800-before-split.bin /path/to/smx800-backup/
```

*(TWRP's `sgdisk` uses `--print`, not `-p`.)*

1. In TWRP, run **Reboot → Recovery** so the kernel re-reads the updated GPT.
2. Run **Wipe → Format Data** (type `yes`). Note: Android Settings may round the UI storage label up to "64 GB", while the kernel strictly enforces the `50.00 GiB` GPT bound.
3. Copy the printed `first_lba` and `last_lba` of `macosroot` into `board.toml` under `[userdata]`.

---

## Step 5: Build macOS Artifacts on GitHub Actions

Because `xnu-12377` requires **Xcode 26.6 / Apple Clang on macOS**, all 4 Apple-side artifacts are built in your **public** GitHub fork (free unlimited `macos-26` runners) and **AES-256-CBC encrypted** before upload so no Apple binaries are exposed publicly.

1. In your fork: **Settings → Secrets and variables → Actions**, add:
   - `ARTIFACT_KEY`: a strong random passphrase (used to encrypt/decrypt all uploaded artifacts)
   - `UNIXNU_ACCOUNT_PASSWORD`: the password for the macOS user account created in the Data seed
2. Run these 4 workflows on branch `main`:
   - **`macOS kernel`** (`macos-kernel.yml`) → `gts8pwifi-macos-kernel` (`kernel.macho`)
   - **`macOS runtime`** (`macos-runtime.yml`) → `gts8pwifi-macos-runtime` (`runtime-addon.bin`, hashes)
   - **`macOS roots`** (`macos-roots.yml`, `roots=true`, `seed=true`, `data_gib=32` for the 50/55.5 GiB split) → `gts8pwifi-macos-roots` (`OS.raw`, `SystemOS.raw`, `App.raw`, `data.dbr`)
   - **`macOS Wi-Fi service`** (`macos-wifi-service.yml`) → `gts8pwifi-macos-wifi-service` (`unixnu-wpa_supplicant`, `unixnu-absentd`)
3. Download the artifacts to your Linux PC and decrypt each `.enc` archive with your `ARTIFACT_KEY`:
   ```bash
   openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass pass:"YOUR_ARTIFACT_KEY" \
     -in artifact.tgz.enc | tar -xzf - -C /path/to/macos-work/
   ```
   *(Prefer passing the key via `-pass env:ARTIFACT_KEY` or `-pass file:...` so it stays out of shell history.)*

---

## Step 6: Extract Your Own Firmware & Assemble Images

Never download or redistribute Samsung/Qualcomm vendor firmware — pull it **read-only from your own tablet in TWRP** (`/vendor/firmware_mnt/image/` or `/vendor/firmware/`):

- **GPU:** `a730_zap.elf`, `a730_sqe.fw`, `gmu_gen70000.bin`
- **Wi-Fi (QCA6490 / WCN6855):** `amss20.bin`, `m3.bin`, `regdb.bin`, `bdwlan.elf`, `bdwlang.elf`

Then on your Linux PC:

1. **Pack the Wi-Fi raw firmware table (`GTS8FW01`):** use `scripts/host/pack-raw-firmware.py` to build `wifi-fw-table.bin` from your 5 Wi-Fi files.
2. **Merge the runtime addon & owner trust bundle:** follow [docs/macos-wifi.md](docs/macos-wifi.md) using `scripts/host/addon-merge.py` (GPU firmware + `unixnu-wpa_supplicant` + `unixnu-absentd` + `wpa_supplicant.conf` + LaunchDaemon plist) and `scripts/host/trust-add.py` to add all CDHashes to `owner-trust.bundle`.
   - **65 MiB ABL ramdisk limit:** Samsung's ABL loads `vendor_boot` (~20 MiB on SM-X800) plus the compressed `boot` ramdisk top-down from `0xB8000000`. Keep the encoded `boot` ramdisk at or below **`65.00 MiB` (`68,157,440` B)**. Because `sbin/bluetoothd` pushes the addon over 65 MiB, strip Bluetooth entries (`sbin/bluetoothd`, `sbin/BlueTool`, `lib/QcaBTType0.dylib`, `gts8-firmware/bt/*`) when packing `runtime-addon-boot1.bin` so GPU Metal + Wi-Fi + Touch + USB all fit (~60.45 MiB encoded).
3. **Generate `root-policies.bin` and `macosroot.img` (`SHNGROOT` v2):** build `root-policies.bin` from `scripts/policies/macos-27.3-26C5035r` and assemble `macosroot.img` (`OS.raw` + `SystemOS.raw` + `App.raw` + verity trees, ~16.39 GiB, leaving room for the 32 GiB Data volume + 1 GiB reserve).
4. **Build `payload.img` and `boot-macos.img`:**
   ```bash
   WORK=/path/to/macos-work
   DEV=/path/to/UniXNU-gts8pwifi
   UX=/path/to/UniXNU
   UEFI=/path/to/uefi-sheng
   CHIP_ID="$(cat "$WORK/unique-chip-id.txt")"

   python3 "$UX/unixnu" payload -D "$DEV" --os macos-27 --uefi "$UEFI" \
     --kernel "$WORK/kernel/kernel.macho" \
     --owner-trust-cache "$WORK/owner-trust.bundle" \
     --data-ramdisk "$WORK/roots/data.dbr" \
     --gpu-addon "$WORK/runtime-addon-boot1.bin" \
     --unique-chip-id "$CHIP_ID"

   python3 "$UX/unixnu" bootimg -D "$DEV" --os macos-27 --uefi "$UEFI" \
     --fd "$UEFI/Build/gts8pwifiPkg/DEBUG_CLANGPDB/FV/SILICIUM_UEFI.fd" \
     --dtb "$UX/out/gts8pwifi-dtb/gts8pwifi.dtb" \
     --ramdisk "$UX/out/gts8pwifi/macos-27.3-26C5035r/gts8pwifi_macos/payload/payload.img" \
     -o "$WORK/boot-macos.img"
   ```
   Verify `kernel_args` is `<= 1000` bytes (DarwinBoot limit), total image `<= 96 MiB`, and encoded ramdisk `<= 65 MiB`.

---

## Step 7: Flash `macosroot.img`, Wi-Fi Table & `boot-macos.img`

> [!IMPORTANT]
> **Do NOT use `adb exec-in 'dd ...'` to write `macosroot.img`.** Under TWRP toybox, short reads over `adb exec-in` misalign and corrupt 4K-sector block writes. Use the chunked `adb push` flasher below instead.

1. **Flash `macosroot.img` (512 MiB chunks, per-chunk SHA-256 + final readback check):**
   ```bash
   python3 scripts/dualboot/flash-macosroot.py /path/to/macos-work/macosroot.img
   ```
2. **Write the Wi-Fi firmware table (`GTS8FW01`) 512 MiB before the end of `macosroot`:**
   ```bash
   PART_BYTES=$(adb shell 'blockdev --getsize64 /dev/block/by-name/macosroot' | tr -d '\r')
   SEEK=$(( PART_BYTES / 4096 - 131072 ))
   adb push /path/to/macos-work/wifi-fw-table.bin /tmp/wifi-fw-table.bin
   adb shell "dd if=/tmp/wifi-fw-table.bin of=/dev/block/by-name/macosroot bs=4096 seek=$SEEK conv=fsync && sync && rm -f /tmp/wifi-fw-table.bin"
   ```
   Read back the written blocks and confirm the SHA-256 matches your local `wifi-fw-table.bin`.
3. **Stage `/cache/dualboot/` for PC-free OS switching:**
   ```bash
   adb shell 'mkdir -p /cache/dualboot'
   adb push /path/to/smx800-backup/boot-stock.img /cache/dualboot/boot-android.img
   adb push /path/to/macos-work/boot-macos.img /cache/dualboot/boot-macos.img
   adb push scripts/dualboot/switch-os.sh /cache/dualboot/switch-os.sh
   adb shell 'chmod 0755 /cache/dualboot/switch-os.sh && sync'
   ```
   Verify `sha256sum` of both `.img` files on the tablet matches your host.
4. **Flash `boot-macos.img` and reboot into macOS 27.3:**
   ```bash
   adb shell 'sh /cache/dualboot/switch-os.sh /cache/dualboot/boot-macos.img --reboot'
   ```
   First boot takes **2–5 minutes** while APFS initializes the 32 GiB Data volume. (Exit code `255` from ADB disconnecting on reboot is normal.)

---

## Step 8: Post-Install Tuning, OS Switching & Debugging

### Prevent the 4.5 GiB RAM Jetsam Thrash (Critical!)
Out of the box, macOS 27.3's animated wallpapers, Widgets, and Spotlight fill the 4.5 GiB contiguous RAM window and trigger a jetsam kill/respawn storm that heats the SoC and drags frame rates to 1–4 FPS. After first login:

1. **System Settings → Wallpaper:** pick a **plain solid color** (stops `WallpaperAerialsExtension`).
2. **System Settings → Accessibility → Display:** turn on **Reduce transparency** and **Reduce motion**.
3. **Disable Spotlight indexing** in Terminal:
   ```bash
   sudo mdutil -a -i off
   ```
4. Remove desktop Widgets and turn off Siri / automatic updates.

### Switching Between macOS and Android
- From **macOS**, open **Chess.app** (`twrp-app=Chess`) to reboot directly into TWRP.
- From **TWRP** (or rooted One UI 7.0 via `su -c`):
  ```bash
  sh /cache/dualboot/switch-os.sh /cache/dualboot/boot-android.img --reboot   # Android
  sh /cache/dualboot/switch-os.sh /cache/dualboot/boot-macos.img --reboot     # macOS
  ```

### Pulling the Kernel Log
With `log=1`, macOS appends its full `dmesg` (`GTS8LOG2`) to the last 32 MiB of `macosroot` every 2 seconds. From TWRP:

```bash
bash scripts/host/read-mac-log.sh mac-log.txt
```

---

## Step 9: Rollback & Trying Linux

### Full Rollback to Single-Partition Stock Android
```bash
bash scripts/dualboot/restore-partition-table.sh /path/to/smx800-backup             # dry-run
bash scripts/dualboot/restore-partition-table.sh /path/to/smx800-backup --execute   # restores GPT + boot
```
If TWRP itself is gone, boot Download Mode and flash matching One UI 7.0 stock firmware via Odin (`BL` + `AP` + `CSC`, **not** `HOME_CSC`).

### Reusing `macosroot` (`sda39`) for Linux
If you want to experiment with Linux later, you do **not** need to repartition or wipe Android (`sda38`, 50 GiB) — you can format and reuse the existing `sda39` (`55.47 GiB`) partition directly as your Linux rootfs.
