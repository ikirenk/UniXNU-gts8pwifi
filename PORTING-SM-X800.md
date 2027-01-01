# Galaxy Tab S8+ Wi-Fi (`SM-X800`, `gts8pwifi`) — macOS Port & Dual-Boot Runbook

This branch (`gts8pwifi-port`) adapts [`Jakjjeong/UniXNU-gts8wifi`](https://github.com/Jakjjeong/UniXNU-gts8wifi) (Samsung Galaxy Tab S8, `SM-X700`) to the **Samsung Galaxy Tab S8+ Wi-Fi (`SM-X800`, `gts8pwifi`)**, using verified hardware facts from [`aaronsb/sm-x800-linux`](https://github.com/aaronsb/sm-x800-linux).

---

## 1. Dual-Boot & A/B Slots on `SM-X800`

- **There are NO A/B slots on the Galaxy Tab S8+.** Confirmed from `sm-x800-linux/device-facts/partitions-by-name.txt` (98 entries) and `slot-and-sizes.txt` (`slot_suffix` is empty):
  - `boot`: `sda25` (96 MiB = `98304 KiB`)
  - `recovery`: `sda26` (stock recovery / TWRP target)
  - `vendor_boot`: `sda27`
  - `super`: `sda28` (~10.4 GiB)
  - `dtbo`: `sda34` (8 MiB)
  - `vbmeta`: `sde20`
  - `userdata`: `sda38`
- **How dual-boot works without A/B slots (same model as `ubuntu-galaxy-tab-s9-ultra`):**
  1. Shrink `userdata` and create a separate **`macosroot`** partition on LUN 0 (`sda`) to hold the macOS `SHNGROOT` image.
     - `drivers/ShengUfs/RootLayout.h`, `package/Gts8WifiFile.c`, and `package/SourceStorage.cpp` in this port are already patched to **prefer `macosroot`** and only fall back to `userdata` if `macosroot` does not exist.
     - Android's `super`, `userdata`, and `vbmeta` (left at `AVB flags=2`) are never rewritten when switching systems.
  2. Keep backups of both `boot.img` images (stock/Magisk One UI 7.0 `boot.img` and UniXNU macOS `boot.img`).
  3. Switch systems by flashing the target `boot.img` from TWRP or a rooted Android shell (`dd if=... of=/dev/block/by-name/boot bs=4M && sync`).
- **Safe Stage 0 testing (before touching `userdata` at all!):**
  - Flashing *only* the UniXNU `boot.img` does **not** wipe Android's `userdata`. It boots UEFI → UniXNU menu → XNU console / hardware probes and stops at root mount. Keep your stock `boot.img` backup handy to flash right back into One UI 7.0.

---

## 2. What Was Ported (`SM-X700` → `SM-X800`)

### Identical Hardware (Reused Directly)
- **SoC / CPU / GIC / SMMU / Timebase:** Qualcomm `SM8450` (`waipio` / `taro`), 4× A510 + 3× A710 + 1× X2, GIC `0x17100000`.
- **GPU:** `Adreno 730` (`build-adreno730.py`, `Gts8GpuProbe.cpp`).
- **Wi-Fi / Bluetooth:** `WCN6855` / `QCA6490` (`pci17cb,1103`, `ath11k`, `Gts8WifiProbe.cpp`, `Gts8BluetoothProbe.cpp`).
- **Audio amplifiers:** 4× Cirrus Logic `CS35L45` on `&i2c4` (`0x990000`) at `0x30`, `0x31`, `0x32`, `0x33`, shared reset GPIO 18, shared IRQ GPIO 19.
- **PMICs & Charger / USB-PD:** `PM8350`, `PM8350C`, `PMR735A`, `PMK8350`, and `MAX77705` on SE5 (`0x994000`, addrs `0x66`/`0x69`/`0x25`).
- **Buttons:** Vol Up (`PM8350` GPIO 6 active low), Vol Down & Power (`PMK8350` PON gen3).
- **Cameras:** `HI1337` + `HI847` + `DW9808` VCM.
- **Splash reserved memory:** `0xb8000000 + 0x2b00000` (45 MiB).

### Ported Changes in This Branch
- **`firmware/Platforms/Samsung/gts8pwifiPkg/` + `firmware/Resources/Configs/gts8pwifi.toml`:**
  - SMBIOS updated to `Galaxy Tab S8+` / `SM-X800` / `gts8pwifi`.
  - SimpleFbDxe GOP updated from `1600×2560` portrait → **`2800×1752` landscape**.
- **`dts/gts8pwifi.dts`:**
  - Added `qcom,msm-id = <0x1c9 0x10000>, <0x1e2 0x10000>` and `qcom,board-id = <0x10008 0x04>`.
- **`board.toml` & `configs/gts8pwifi_*.defconfig`:**
  - Switched board, DT, firmware, bootimg, volume label (`GTS8PESP`), and workflows to `gts8pwifi`.
  - Set `gts8-rotate=0` (native landscape scanout), `gts8-bl-path=1` (single-DSI0 `0xae94000`), and `gts8-touch-diag=0`.
- **`package/Gts8Backlight.cpp` (S6TUUM1 AMSA24VU01 AMOLED):**
  - Single-DSI0 default (`gPath = 1`), accepts command-mode OR video-mode 6G DSI controllers, skips video-done wait in command mode.
  - **11-bit little-endian DCS `0x51`** (`0x020..0x7FF` = `4..420 cd/m²`, stock default `0x5D8`), clamped to `0x7FF` so values never wrap to black.
- **`package/Gts8TouchProbe.cpp` (STMicroelectronics `FTS1BA90A`):**
  - Reuses the exact same `&i2c8` (`0x00a80000`) clocks, GPIO 28/29/46, SMMU stream `0x43`, and GENI DMA I2C transport.
  - Switches protocol from Novatek `NT36523` (`0x01`/`0x62`) to `FTS1BA90A` (`0x49`, device ID `0x39 0x36`, 16-byte events `0x60`/`0x61`, touch-fn `0x30`, clear `0x62`, scan `0xA0`).
  - Applies measured SM-X800 landscape transform (`swap X/Y` + `invert raw X`) onto `2800×1752`.
- **`drivers/ShengUfs/RootLayout.h`, `package/Gts8WifiFile.c`, `package/SourceStorage.cpp`:**
  - Prefers **`macosroot`** (dual-boot) and falls back to **`userdata`** if absent.
- **`.github/workflows/macos-*.yml`:**
  - Retargeted all 6 `macos-26` CI workflows to `gts8pwifi`.

---

## 3. One UI 7.0 Unlock, Backup & Live Hardware Dump Checklist

> [!CAUTION]
> **DO NOT update to One UI 8!** One UI 7.0 (`X800XXU9DYDC` or similar) allows bootloader unlocking (`sys.oem_unlock_allowed = 1`). One UI 8 removes the OEM unlocking path on Samsung tablets.

1. **Back up everything on the tablet** — unlocking the bootloader erases all user data and permanently trips **Knox (`0x1`)**.
2. **Download exact matching One UI 7.0 stock firmware** (e.g., `X800XXU9DYDC`) for your CSC via Frija/SamFW so you can restore via Odin anytime.
3. **Unlock bootloader:** Developer Options → enable *OEM unlocking* → reboot to Download Mode → long-press Volume Up to unlock.
4. **Flash TWRP + disabled `vbmeta` (`AVB flags=2`)** via Odin/Heimdall, then reboot **straight into TWRP** (do not let One UI overwrite recovery).
5. **Back up stock boot partitions + dump live SM-X800 facts** via `adb shell` in TWRP:
   ```sh
   mkdir -p /tmp/smx800-dump
   dd if=/dev/block/by-name/boot of=/tmp/smx800-dump/boot-stock.img bs=4M
   dd if=/dev/block/by-name/vendor_boot of=/tmp/smx800-dump/vendor_boot-stock.img bs=4M
   dd if=/dev/block/by-name/dtbo of=/tmp/smx800-dump/dtbo-stock.img bs=4M
   dd if=/dev/block/by-name/vbmeta of=/tmp/smx800-dump/vbmeta-stock.img bs=4M
   cat /proc/iomem > /tmp/smx800-dump/iomem.txt
   ls -la /dev/block/by-name/ > /tmp/smx800-dump/by-name.txt
   cat /proc/partitions > /tmp/smx800-dump/partitions.txt
   sgdisk -p /dev/block/sda > /tmp/smx800-dump/sda-gpt.txt
   cp /sys/firmware/fdt /tmp/smx800-dump/stock-fdt.dtb 2>/dev/null || true
   ```
   Pull `/tmp/smx800-dump` to your PC and verify:
   - Exact `first_lba`/`last_lba` of `userdata` (or `macosroot` after splitting) → update `[userdata]` in `board.toml`.
   - High DRAM Bank size in `iomem.txt` (8 GiB vs 12 GiB RAM) → update `owned_memory_size` in `board.toml` and `RAM Partition` in `MemoryMapLib.c` if your unit has 12 GiB RAM.
   - `boot` size matches `98304 KiB` (96 MiB) and `vendor_boot` ramdisk size leaves room for the compressed ESP (keep `boot + vendor_boot` ramdisks comfortably below ~85 MiB).

---

## 4. Building macOS 27.3 (`xnu-12377`) via GitHub Actions

Because `xnu-12377` requires **Apple Clang / Xcode 26.6 on macOS**, the kernel, runtime addon, Wi-Fi service, and encrypted Data seed (`data.dbr`) are built on GitHub Actions `macos-26` runners (just like `UniXNU-gts8wifi`):

1. Create a **private** GitHub repository (or fork `Jakjjeong/UniXNU-gts8wifi`) and push this `gts8pwifi-port` branch.
2. Add GitHub Actions secrets (**Settings → Secrets and variables → Actions**):
   - `UNIXNU_ACCOUNT_PASSWORD`: your macOS login password
   - `ARTIFACT_KEY`: a long random passphrase to AES-encrypt downloaded artifacts
3. Run the workflows in Actions:
   - `macOS kernel` (`macos-kernel.yml`) → produces `gts8pwifi-macos-kernel` (`kernel.macho`)
   - `macOS runtime` (`macos-runtime.yml`) → produces `gts8pwifi-macos-runtime`
   - `macOS roots` (`macos-roots.yml`, `roots=true`, `seed=true`) → produces encrypted `gts8pwifi-macos-roots` (`data.dbr`)
   - `macOS Wi-Fi service` (`macos-wifi-service.yml`) → produces `gts8pwifi-macos-wifi-service`
4. Download and decrypt the artifacts on your Linux host, merge your tablet's **own** Wi-Fi/BT/GPU/ADSP firmware (see `docs/macos-wifi.md`), and pack the payload + `boot.img` with `UniXNU`:
   ```sh
   # From ../UniXNU
   ./unixnu payload --kernel /path/to/kernel.macho -D ../UniXNU-gts8pwifi --os macos-27
   ```
5. Flash the resulting `boot.img` from TWRP (`dd if=boot.img of=/dev/block/by-name/boot bs=4M && sync`).
   - On panic, `panic-twrp=35` is set so the tablet automatically reboots back to TWRP after 35 s.
   - To debug touchscreen bring-up on hardware, set `gts8-touch-diag=1` in `board.toml` to dump FTS1BA90A ID/FW/panel info on screen.

---

## 5. Pending / Future Board Deltas (After First Boot)

- **Wacom S Pen (`WEZ01`, `0x56`):** port from `sm-x800-linux/device-facts/wacom-wez01.md` (note: SE14 GPI-DMA is broken in silicon, use bit-banged I2C on GPIO 52/53).
- **Book Cover Keyboard (`stm32-pogo`):** port from `sm-x800-linux/.../stm32-pogo.c` (supply GPIO 70, IRQ GPIO 59).
- **Hall switches:** Cover magnet GPIO 169, S Pen garage GPIO 23.
- **Big CPU cores / thermal tuning & deep sleep:** same open items as `UniXNU-gts8wifi`.
