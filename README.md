# M463 — Debian on a Meizu M1 (m79)

> **STATUS: DISCONTINUED (abandoned 2026-11-20).**
> The software work is complete and fully documented; the phone itself is sidelined by **two
> independent hardware failures**: a **broken charging flex cable (tail-connector assembly)**
> and a **worn-out Volume Down button** (damaged by repeated use in the key combination needed
> to enter preloader / Boot ROM (BROM) mode). The data pins of the
> connector still work, but the power (VBUS, Voltage Bus) pins do not, and the required key
> combination can no longer be held. The phone will not charge, will not power on from USB, and
> cannot be made to enter BROM mode. None of that is fixable in software. This README is an
> archive of what was achieved and what a future owner would need.

---

## What this project was trying to do

Turn a Meizu M1 phone (project codename **m79**, MediaTek MT6752-class SoC (System on a Chip), stock
Flyme 4.2 / Android 4.4.4) into a **headless Debian server** — no Android, no graphical desktop,
just a small armhf (ARM 32-bit) machine you can log into over Secure Shell (SSH).

The design constraints were unusual:

- **Keep the Android `system` partition untouched.** The MediaTek Wi-Fi firmware lives there;
  leaving it in place means it can be copied into Debian later, and restoring Android only
  requires rewriting the `boot` partition.
- **Put the Debian root filesystem (rootfs) in `userdata`** (roughly 5 GB on the real device),
  not in a new partition — no Guid Partition Table (GPT) changes, no risk to sensitive
  calibration partitions.
- **No serial cable available.** The initramfs (initial RAM filesystem) therefore opens a
  Universal Serial Bus (USB) CDC-ACM (Communications Device Class / Abstract Control Model)
  console (`/dev/ttyGS0`) and drops into a rescue shell if the rootfs cannot be mounted.

## What was actually achieved

### 1. A working kernel build pipeline

This repository started as the vendor `meizuosc/m463` Linux 3.10.48 source tree. The build was
repaired and automated:

- Fixed the legacy MediaTek build workflow for a modern Ubuntu host
  (Python 2 for MediaTek scripts, `libmpfr.so.4` compatibility link for GCC 4.9.4,
  `-fcommon` for host tools, non-interactive `silentoldconfig`).
- Added a GitHub Actions workflow (`.github/workflows/`) that builds the `m79` kernel with the
  crosstool GCC 4.9.4 arm-linux-gnueabi (ARM Linux GNU Embedded Application Binary Interface, ABI) toolchain and uploads
  `kernel_m79.bin` plus the generated `.config` as artifacts.
- Enabled framebuffer console and `devtmpfs` support in the configuration.
- Reproducible artifact: `debian/kernel_m79.bin`, 7,347,495 bytes,
  MD5 (Message Digest 5) `b3a9888864b453f55bccff9e6d1c2bf3`.

### 2. Boot ROM communication solved — and an important false alarm debunked

Early attempts concluded that Boot ROM (BROM) mode "only stays alive for 2–4 seconds". That was
wrong. `debian/brom_handshake_v5.py` implements the MediaTek byte-by-byte synchronisation
sequence:

```
host sends A0 -> device replies 5F
host sends 0A -> device replies F5
host sends 50 -> device replies AF
host sends 05 -> device replies FA
```

The older script had caused the failure itself: it never detached the kernel driver or claimed
the USB interface, swallowed every exception, sent all four bytes at once, and then called
`dispose_resources()` — which reset the device. The v5 handshake completes in 0–1 ms.
`debian/prep-usb-clean.sh` is the companion cleanup step for stale host-side USB bindings.

**Safety lesson learned the hard way:** running `mtk.py da seccfg unlock` printed a success
message even though the same log contained
`SEJ Legacy Hardware seems not to be configured correctly`. The written security configuration
was invalid; the phone stopped responding at all — no Universal Asynchronous Receiver /
Transmitter (UART) output, no USB enumeration. It was recovered *without opening the phone*
by writing the previously saved `seccfg` image back, then restoring `boot`. This is why the
red lines below exist.

### 3. Boot image and flashing toolchain

- `debian/mkboot.py` rebuilds MediaTek `boot.img` files: it swaps in a new kernel and ramdisk
  while preserving every other field of the stock header (including the 512-byte MediaTek
  segment headers, `0x88168858` magic, `KERNEL` / `ROOTFS` segment names and 2,048-byte
  page alignment).
- `debian/flash.sh`, `debian/flash_next.py` and `debian/autoflash_server.py` wrap
  `mtkclient` for BROM / preloader-state flashing and verification.
- Stock images were backed up before any experiment: `boot-original.img` (7,655,424 bytes),
  `boot-stock-20261116.img`, `recovery-stock-20261116.img`, `lk-stock.img`,
  `seccfg-read-20261116.img` and `stock_kseg.bin` / `stock_ramdisk.cpio.gz`.
- Iterated boot images `boot-linux-v3.img` … `v16.img`, `boot-v12.img` … `boot-v16.img`,
  plus parallel recovery images. `boot-v16.img` is the final one: on-screen step pages and a
  five-minute rescue countdown followed by a forced reboot.

### 4. A complete Debian rootfs, built and pre-configured

- Debian armhf (bookworm) root filesystem, built with `debian/mkroot.py` and
  `debian/configure-rootfs.sh`.
- `busybox` init plus `mdev` (the kernel config has no `devtmpfs` in the original vendor setup),
  Dropbear SSH on port 22, `wpa_supplicant`, `udhcpc` and a `wifi-up` helper.
- First boot expands the rootfs with `resize2fs` to fill the partition.
- Wi-Fi setup uses the untouched Android `system` partition: mount it read-only, run the vendor
  `/system/bin/wmt_loader` with its own linker and `LD_LIBRARY_PATH`, then bring up `wlan0`.
  Credentials were preloaded in `/etc/wifi.conf`.
- Two packaging pitfalls are documented in `debian/HANDOVER.md`: extracting Debian packages with
  `dpkg-deb -x` destroys usrmerge symlinks (use `--fsys-tarfile | tar -x --keep-directory-symlink`),
  and running `ldconfig -r` on the host produces an empty cache (must run inside a `chroot`
  with QEMU user-mode emulation).
- Root cause of the first failed switch into Debian: the rootfs was missing `/bin/busybox`, so
  `/sbin/init` was a dangling symlink. Fixed and reflashed. A second bug — a missing `/cache`
  mount point — made the boot image's ext4 write path fail. Both are fixed in later versions.

### 5. A "black box" that solved the no-logs problem

For a long time the phone appeared to be hung at the vendor logo with no output anywhere. The
black-box scheme proved that **it was actually running — just invisible**:

- The MediaTek platform already keeps the last 64 KB of kernel messages in reserved DRAM
  (Random Access Memory) at `0x43F00000` and exposes it as `/proc/last_kmsg2`. No new kernel
  driver was needed. `debian/AUDIT.md` records a five-point technical audit showing that adding
  `pstore` / `ramoops` would be redundant and risky.
- The PID 1 (Process ID 1) script in the initramfs reads that "last words" buffer, gathers
  `dmesg`, the real bootloader command line, `boot_mode`, storage identity and partition data,
  and writes them into the `cache` partition. It repeats every five seconds for over a minute,
  so the last successful write reveals exactly where the kernel died.
- `debian/BLACKBOX.md` explains the mechanism and how to interpret each result.
- Measured result: kernel and initramfs stayed alive for **64 seconds** with rolling writes
  (uptime samples 1.49 → 6.97 → 53.67 → 58.80 → 64.06) and 315 KB of diagnostics were read back
  from the 8 MB offset in `cache`. The "stuck at logo" symptom was never a hang by itself.
- The old CI (Continuous Integration) kernel panic was recovered from `expdb`:
  `kernel BUG at ddp_manager.c:1115` — the reason early self-built kernels went black.
- The stock bootloader command line contains `printk.disable_uart=1`, which explains years of
  "no serial logs" on this platform.

The framebuffer status pages were redrawn after the panel parameters were read from the stock
kernel: 768 × 1280 portrait, 32 bits per pixel, red/green/blue/alpha byte order, three buffers.
Earlier pages had been drawn at landscape resolution and were unreadable.

### 6. Automated capture of a very short BROM window

Boot ROM (USB product ID 0003) windows were too short for `mtkclient` to connect (its start-up delay is about
three seconds), so the stable channel was the preloader standby state `0e8d:2001` — reached by
holding Volume Down while plugging in the cable. A "hunter" script on the helper machine watched
for that USB ID and flashed `boot-v16.img` automatically as soon as the phone appeared, with a
"warm" flashing session already running. The hardware failures described below (dead VBUS (Voltage
Bus) pins and a failing Volume Down button) meant this path was never exercised to completion.

## Why it stopped: the hardware

Diagnosis on 2026-11-20, confirmed by the owner:

- The **charging flex cable / tail-connector daughterboard is damaged**, not the main board.
- The USB **data** pins are fine: a 7.5 MB image transferred at full speed through the same
  connector. The **power (VBUS) pins are dead**: no charging icon on plug-in, no power-on from
  USB, no Boot ROM (BROM) entry, and removing/refitting the battery makes no difference.
- Software restart does not help: with no VBUS detected, the read-only memory (ROM) skips USB
  initialisation altogether — which is why the standby-state "hunter" never saw an enumeration.
- **The Volume Down button is also broken**, worn out by the repeated long key combinations used
  throughout the flashing attempts. On this phone that button is not optional: entering the
  preloader standby state `0e8d:2001` (the only stable flashing channel) requires holding
  Volume Down while plugging in the cable, and the panic-loop recovery procedure required
  holding it through a full 15-second power-key press. With the button failing, that last
  remaining path is gone too — even if the connector could be worked around.
- Consequence: two independent hardware faults stack up. The phone can neither be powered /
  charged nor reliably forced into Boot ROM (BROM) mode. **Repairs would require both a new
  charging flex cable / tail-connector board and a Volume Down button (or its flex)** — both
  routine repair-shop jobs, but more than this project is worth. The battery (BT43) is
  removable and can be charged externally in the meantime.

Everything on the software side — images, scripts, documentation, recovery path — is ready.
If the cable is ever replaced, the work can be resumed where it left off; see
`debian/HANDOVER.md` for the exact sequence.

## Repository layout

| Path | Contents |
|---|---|
| `kernel/` | MediaTek 3.10.48 kernel source for m71 / m79 |
| `mediatek/` | MediaTek build system and project configuration |
| `build.sh` | Top-level kernel build entry point (`./build.sh m79`) |
| `.github/workflows/` | GitHub Actions kernel build with GCC 4.9.4 crosstool |
| `debian/README.md` | Original architecture notes for the Debian port |
| `debian/HANDOVER.md` | **Current master document**: verified facts, flashing steps, red lines |
| `debian/AUDIT.md` | Five-point technical audit of the black-box / log-recovery plan |
| `debian/BLACKBOX.md` | Black-box principle, usage and result interpretation |
| `debian/ONESHOT-BRIEF.md` | Briefing prepared for an external helper |
| `debian/SESSION-20261119.md` | "All links work" day: detailed test results |
| `debian/mkboot.py` | Rebuild MediaTek boot images from a stock base |
| `debian/mkroot.py`, `debian/configure-rootfs.sh` | Root filesystem construction |
| `debian/brom_handshake_v5.py` | Byte-by-byte Boot ROM (BROM) handshake diagnosis |
| `debian/*.img`, `debian/*.cpio.gz` | Archived boot / recovery images and initramfs variants |
| `debian/MT6752_Android_scatter.txt` | Partition layout used for verification |
| `schematic/` | Reference schematic PDF |

## Red lines (learned from actual mistakes)

1. **Never write the `preloader` partition.** It is the last line of defence.
2. **Never run `mtk.py da seccfg unlock` on this chip** — the SEJ (Secure Engine) legacy path
   reports success while writing an invalid block, which makes the phone completely unresponsive.
3. **Back up `lk`, `seccfg`, `boot` and `recovery` before any mutation**, and verify by reading
   them back.
4. **Confirm `PARTNAME` before writing any partition.** Never touch `nvram`, `proinfo`,
   `nvdata` or the GUID Partition Table (GPT).
5. Restoring a saved `seccfg` image and the stock `boot` image brought a seemingly dead phone
   back to life without disassembly — try that before assuming a hard brick.

## Building the kernel (for a future repaired device)

You need Python 2, a GCC 4.9.4 ARM cross-toolchain, 32-bit host libraries and the MediaTek
build scripts:

```sh
# native / hosted build
PATH=/path/to/gcc-4.9.4-nolibc/arm-linux-gnueabi/bin:$PATH ./build.sh m79

# or use the GitHub Actions workflow "Build m79 kernel" (workflow_dispatch)
```

The artifact is `kernel_m79.bin`. The supplied `debian/mkboot.py` can then place it into a copy
of the stock `boot` image together with a replacement ramdisk.

## Credits and licence

Forked from [meizuosc/m463](https://github.com/meizuosc/m463), the vendor-released kernel source
for the Meizu M463 family. Original kernel code retains its upstream licence (see `kernel/COPYING`).
All added scripts, images and documentation in `debian/` are personal experiment artefacts,
provided as-is with no warranty — in particular, flashing them can permanently damage a device.
