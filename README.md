# macOS on the Galaxy Tab S8+ (SM-X800)

An experimental port of **macOS 27.3 (26C5035r)** to the **Samsung Galaxy Tab S8+ Wi-Fi** (`gts8pwifi`, Snapdragon 8 Gen 1 /
SM8450, 2800×1752 AMOLED), built with [UniXNU](https://github.com/UniXNU) and ported from
[Jakjjeong/UniXNU-gts8wifi](https://github.com/Jakjjeong/UniXNU-gts8wifi). It supports dual-booting alongside Android
(`One UI 7.0`, bootloader binary ≤ `9`) by splitting internal `userdata` into `userdata` (Android) + `macosroot` (macOS).
See [INSTALL-SM-X800.md](INSTALL-SM-X800.md) for the step-by-step build & install guide, and [PORTING-SM-X800.md](PORTING-SM-X800.md) for SM-X800 hardware deltas, dual-boot layout, backup, and rollback details.

> [!WARNING]
> **This is a hobby project and not a ready-to-flash ROM.** You need an unlocked bootloader, TWRP, a Linux PC, and the patience
> to build macOS artifacts yourself (only open-source TWRP, disabled `vbmeta`, and Stage 0 UEFI binaries may be shared).
> **Dual-boot repartitioning erases Android data**, and macOS can overheat, crash, or lose your files. You do this at your own risk.

## Current SM-X800 (`gts8pwifi`) Status

- **Verified working on SM-X800 (`X800XXS9DYI1`, One UI 7.0, 8 GiB RAM):**
  - TWRP 3.7.0 (`twrp-12.1`) built via [`.github/workflows/twrp-gts8p.yml`](.github/workflows/twrp-gts8p.yml) + `vbmeta_disabled.tar` (`--flags 3`).
  - Read-only stock backup & binary GPT backup (`scripts/dualboot/backup-and-dump.sh`).
  - Stage 0 Silicium UEFI boot on the `2800×1752` AMOLED panel (`qcom,board-id = <0x10008 0x04>`, `0xb8000000 + 0x2b00000` splash).
  - Dual-boot GPT split (`sda38` `userdata` 50.00 GiB + `sda39` `macosroot` 55.47 GiB) and `switch-os.sh` OS switching.
  - **macOS 27.3 (`26C5035r`) booted to desktop** via `SHNGROOT` v2 + APFS Data volume.
  - **Adreno 730 GPU (`AGXAccelerator` / `NativeAdrenoMetal`)** — **30–57 FPS bursts** observed with `gpu-pin=12` before RAM saturation.
  - **`S6TUUM1 AMSA24VU01` AMOLED backlight** (11-bit LE DCS `0x51` over DSI0 + CoreBrightness slider working).
  - **`FTS1BA90A` touchscreen (`i2c@a80000`, `0x49`)** — working after adding RPMh power rail voting (`ldoc8` 1848 mV + `ldoc7` 3300 mV) + 3× ID retry in `package/Gts8TouchProbe.cpp`.
  - **USB-C host** (`xhci=1`, external HID devices enumerated).
- **Still in bring-up:**
  - **Wi-Fi (`WCN6855`):** updated 3 SM-X800 `qcom,pcie-phy-ver = 0x68` calibration bytes in `package/Gts8WifiPcie.h` and forced `ldob5`/`ldob6` RPMh voting when SPMI returns `apid -1`; PCIe link bring-up still needs further testing.
- **Realistic ceiling / current usability:**
  - **Published as a working proof-of-concept / foundation to build on.** On the 8 GiB SM-X800, macOS 27.3 remains **unusably slow in daily use** because XNU ARM64 requires one contiguous DRAM block (~**4.5 GiB** usable of 8 GiB), triggering heavy memory compression and Jetsam thrashing. (12 GiB SM-X800 variants or further RAM/daemon trimming may perform better.)
  - **Graphics:** Metal-on-Adreno translation peaks around ~25–38 FPS sustained under passive cooling.

## Upstream Feature Matrix (SM-X700 Reference)

The table below reflects what works on the closely related upstream SM-X700 (`gts8wifi`) port that this repository is ported from.

| Feature | Status |
| --- | --- |
| Display (landscape), touch, GPU acceleration | Works. **Major speedup:** the Adreno GPU had been pinned at its minimum clock (~220 MHz); it now runs up to 818 MHz (`gpu-pin`), which makes the whole desktop much snappier. It's still a Metal-on-Adreno translation (no native driver), so not as fast as a real Mac, but a world apart from before |
| Reduced-resolution mode | **Experimental, not recommended.** `gts8-fb-scale=<50-99>` renders the desktop smaller and upscales it. Input feels snappier (less to draw), but the upscale forces a slow CPU copy that drops the frame rate (full res ~38 fps peak, 75% ~14, 50% ~18) and adds tearing/noise. Off by default; the fast GPU present path cannot resize, which is why it is slower |
| Brightness slider, volume and power buttons | Works |
| Wi-Fi | Networks are listed and joined in System Settings (2.4 and 5 GHz, tested with one WPA2 router). Has run over an hour without dropping. Now interrupt-driven (no more polling, ~10% of a core saved) |
| Bluetooth mouse and audio | Works. Earphones play music (A2DP); a call-audio (SCO) headset is not used |
| Storage (files survive a restart) | Works |
| Battery level, charging (5 V and 9 V USB PD) | Works. A charge-priority mode (`gts8-chg=3`) keeps charging at 9 V even while the board is warm from use (the charger-IC and battery limits still apply), so the battery no longer drains while plugged in |
| USB hub, keyboard, MIDI keyboards, FAT32 sticks | Works |
| USB audio interface (tested: SSL 2 MKII) | Mostly works; playback sometimes fails to start and needs a second try |
| Built-in speakers | Works, with a low volume limit. **Samsung's speaker protection is not running** |
| CPU | The four small cores (up to 1.57 GHz) and the three big A710 cores (up to ~2 GHz) run under a temperature cap: the big cores switch on below 50 °C and off at 52 °C. The X2 prime core stays off |
| USB tethering from an Android phone | **Experimental**, and off while Wi-Fi is built in. It can stall after plugging in. Tested only with a Galaxy S25 (Android 17) |
| Video | No hardware decoding: YouTube stutters even at 360p |
| Cameras | **New:** rear (with autofocus) and front work as normal macOS cameras, 960x720 at 30 fps, one at a time (tested in Firefox). Photo Booth does not open yet. See `docs/macos-camera.md` |
| Microphones, sleep | Do not work |
| Signing in to an Apple Account (App Store, iCloud) | Does not work. The network and clock are fine and Apple's servers are reached, but the sign-in needs device attestation from a Secure Enclave, which this tablet does not have |
| Apps with Apple's DRM, such as Music | Do not work |

The first 10 to 15 minutes after a restart are slow, because macOS does a lot of work in the background.

Because the App Store cannot sign in, apps are installed from `.dmg` or `.pkg` files downloaded from each developer's own site. Pick the Apple Silicon (arm64) build; Intel-only apps do not run.

## Tips

- **Date and time:** keep *Set time and date automatically* on, and pick your time zone by hand (System Settings › General › Date & Time, or `sudo systemsetup -settimezone Asia/Seoul`). The tablet has no clock macOS can read yet, so every boot starts up to a day behind until the network time arrives (about a minute after Wi-Fi connects). A time set by hand is forgotten at the next restart, and a wrong clock makes websites and sign-ins fail with certificate errors. Automatic time zone does not work, because Location Services does not.
- **Memory:** macOS gets about 4.5 GB of the tablet's RAM. Running several heavy apps at once (a DAW, Splice, a browser) fills it; macOS then starts compressing memory and closing background processes, and logins or live connections inside apps drop. Close what you are not using.

## Please do not

- **install macOS updates.** The port is made for exactly this build; turn automatic updates off.
- **turn on FileVault or Lockdown Mode.** Neither has been tested, and FileVault could cost you your data.
- leave the tablet charging unattended or on something soft. It gets warm.

## What is in this repository & Legal / Redistribution Rules

This repository contains drivers, kernel patches, documentation, and build scripts for this tablet. **It contains no macOS and no Samsung or Qualcomm firmware.**

- **Safe to publish publicly (e.g., GitHub Releases):**
  - Open-source repository code, patches, and documentation (`BSD-2-Clause-Patent` / `MIT` / `GPL-2.0-only` as marked).
  - `twrp-gts8p-SM-X800.tar` built from `.github/workflows/twrp-gts8p.yml` (with attribution/links to the upstream GPL source repositories).
  - Synthetic `vbmeta_disabled.tar` (`--flags 3` empty AVB descriptor header, no vendor images).
  - Stage 0 UEFI-only boot image (`gts8pwifi-stage0-uefi-boot.img`, built with `--ramdisk none` — no XNU, no macOS, no vendor blobs).
- **MUST NOT be redistributed publicly:**
  - Any macOS OS / SystemOS / App images (`OS.raw`, `SystemOS.raw`, `App.raw`, `data.dbr`, `macosroot.img`).
  - Built macOS kernels or boot images (`kernel.macho`, `payload.img`, `boot-macos.img`) — they contain Apple binaries and GPL-2.0-derived Wi-Fi code.
  - Runtime addons (`runtime-addon*.bin`) or any Samsung/Qualcomm vendor firmware (`a730_*`, `gmu_*`, `amss20.bin`, `m3.bin`, `regdb.bin`, `bdwlan*.elf`, `hpbtfw*`, `hpnv*`).
  - Personal device backups (`efs`, `sec_efs`, `persist`, `boot-stock.img`), `unique-chip-id.txt`, or encryption secrets (`ARTIFACT_KEY`, `UNIXNU_ACCOUNT_PASSWORD`).

| Path | Contents |
| --- | --- |
| `package/` | The tablet's drivers: USB, battery and charging, speakers, backlight, buttons, touch, Wi-Fi, tethering, cameras |
| `tools/camera/` | The macOS camera extension and a camera test |
| `drivers/Ath11kWifi/` | Builds Linux's ath11k driver for XNU from fetched sources |
| `patches/` | Changes to XNU and UniXNU |
| `scripts/` | Build, packaging and test scripts (`scripts/dualboot/` holds backup, split, chunked `flash-macosroot.py`, switch, and rollback scripts) |
| `board.toml`, `configs/`, `dts/` | The board's configuration (`gts8pwifi` / SM-X800) |
| `INSTALL-SM-X800.md` | Complete step-by-step build, install, tuning, and rollback guide |
| `PORTING-SM-X800.md` | SM-X800 porting notes, hardware deltas, dual-boot layout, and bring-up results |
| `docs/macos-data-seed.md` | Making the macOS account and data volume |
| `docs/macos-wifi.md` | How Wi-Fi works and how to build it in |
| `docs/macos-camera.md` | How the cameras work and how to build them in |
| `.github/workflows/` | macOS runner workflows plus `twrp-gts8p.yml` (builds TWRP 3.7.0 for `gts8p` / SM-X800) |

## Building

Follow [INSTALL-SM-X800.md](INSTALL-SM-X800.md) for the full step-by-step SM-X800 dual-boot guide. In short: TWRP is built by
`.github/workflows/twrp-gts8p.yml` (no secrets needed), the macOS kernel, graphics runtime, Wi-Fi service, and data volume are
built by the `macos-*.yml` workflows in your own public fork with your own secrets (`ARTIFACT_KEY`, `UNIXNU_ACCOUNT_PASSWORD`), and
the boot image is assembled on a Linux PC with UniXNU and flashed from TWRP via `scripts/dualboot/flash-macosroot.py` and `switch-os.sh`.

## Credits

This port is based on [Jakjjeong/UniXNU-gts8wifi](https://github.com/Jakjjeong/UniXNU-gts8wifi) (Galaxy Tab S8 / SM-X700),
with SM-X800 hardware facts and bring-up references from [aaronsb/sm-x800-linux](https://github.com/aaronsb/sm-x800-linux).
Upstream stands on [UniXNU](https://github.com/UniXNU) and its device ports, above all the Xiaomi 12 port
([UniXNU-cupid](https://github.com/obaosp/UniXNU-cupid)), which this repository started from, and the Xiaomi ports whose
audio, storage, display and network code it reuses. Wi-Fi is Linux's ath11k, mac80211 and cfg80211 on UniXNU's
[Ath12kWifi](https://github.com/UniXNU/Ath12kWifi) module, with wpa_supplicant. The firmware side uses [Mu-Silicium](https://github.com/Project-Silicium/Mu-Silicium). Hardware details come from mainline Linux
and from the kernel source Samsung publishes. Much of the code was written with Claude.

## License

Each source file names its license in an SPDX line: mostly BSD-2-Clause-Patent (see `LICENSE`) and MIT; `package/Gts8QbtBoot.c`
is GPL-2.0-only. The Linux sources that the Wi-Fi build fetches are partly GPL-2.0, one more reason not to publish built kernels. Files without such a line that came from other projects stay under their authors' terms.

Not affiliated with Apple, Samsung or Qualcomm. macOS is a trademark of Apple Inc.
