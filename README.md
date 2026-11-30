# Kindle Storage Filler (KindleFill)

Native macOS GUI app and CLI tools to fill Kindle storage down to ~80 MB free before jailbreaking — preventing automatic over-the-air (OTA) firmware updates — and cleanly remove filler files afterward. Works with both **MTP** Kindles (such as the Kindle Colorsoft) and **USB Mass Storage** Kindles (such as the Paperwhite 11th generation).

[![Build](https://github.com/Jo-ReverseLab/kindle-storage-filler/actions/workflows/build.yml/badge.svg)](https://github.com/Jo-ReverseLab/kindle-storage-filler/actions/workflows/build.yml)
[![OpenSSF Scorecard](https://api.securityscorecards.dev/projects/github.com/Jo-ReverseLab/kindle-storage-filler/badge)](https://securityscorecards.dev/viewer/?uri=github.com/Jo-ReverseLab/kindle-storage-filler)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
![Platform: macOS 13+](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey)

<p align="center">
  <img src="docs/images/fill-in-progress.png" alt="KindleFill filling a Kindle Paperwhite over USB Mass Storage: writing FILLER_007.dat at 15.5 MB/s, 3072 of 13384 MB written, with storage bar and Activity Log" width="680">
</p>

> **Warning:** Modifying your Kindle or jailbreaking it goes against Amazon's terms of use and carries a small risk of bricking your device. This software is provided as-is without warranty (see [LICENSE](LICENSE)). Always check current instructions on [kindlemodding.org](https://kindlemodding.org/jailbreaking/prevent-auto-update/).

## Why this exists

Depending on the model, a Kindle connects to a Mac in one of two ways:

- **MTP (*Media Transfer Protocol*)**, for example the **Kindle Colorsoft**. The Kindle does not appear as a drive in Finder, so filler scripts that write to a mounted volume do not work. Standard `libmtp` CLI commands (`mtp-detect`, `mtp-files`, `mtp-sendfile`, `mtp-rm`) also open a new MTP session per command. The Colorsoft drops its MTP connection as soon as the first session closes and must be unplugged and replugged before another session works.
- **USB Mass Storage**, for example the **Kindle Paperwhite 11th generation** and the **Kindle 11th generation (2022)**. The Kindle mounts as a drive under `/Volumes/Kindle`.

**KindleFill** detects which mode the connected Kindle uses and handles both:

- **MTP Kindles:** each action (**Fill**, **Clean Up**, **Preview**, or **Inspect**) runs inside **one continuous MTP session**, using sparse temporary files on the Mac so no local disk space is wasted.
- **USB Mass Storage Kindles:** KindleFill writes, inspects, and cleans directly on the mounted volume, with live progress, clean cancellation, and a strict check that the target really is a Kindle. No unplug and replug is needed between actions.

## Tested devices

| Kindle | Firmware | USB mode | Tested |
| --- | --- | --- | --- |
| Kindle Colorsoft (16 GB) | not readable over MTP | MTP | Complete fill to 84 MB free ([measured run below](#real-world-run-kindle-colorsoft-16-gb-2026-11-27)), passive detection, Inspect |
| Kindle Paperwhite 11th gen (16 GB) | 5.19.2 | USB Mass Storage | Complete fill to 84 MB free ([measured run below](#real-world-run-kindle-paperwhite-11th-gen-16-gb-2026-11-28)), passive detection with firmware readout, Inspect, Stop during a fill, Preview, Clean Up |
| Kindle 11th gen, 2022 (16 GB) | 5.19.2.0.1 | USB Mass Storage | Detection when plugged in while the app runs, Inspect, short fill (64 MB) with Stop, Preview, Clean Up |

Other models probably work if they use one of the two modes. Reports from other models are welcome.

## Under the hood

- **One C helper process per action.** `libmtp` transfers block on USB I/O. Running them in `kindlefill`, `kindleclean`, or `kindlels` keeps the SwiftUI app responsive, and **Stop** sends `SIGTERM` so the helper aborts the transfer and deletes its unfinished file.
- **USB detection without touching MTP.** The app polls the macOS IORegistry for Amazon's vendor ID (`0x1949`) and the kernel `IORegistryEntryID`. A USB Mass Storage interface (`bInterfaceClass == 8`) tells it the two modes apart. It never opens an MTP session, so the Kindle's single usable session stays free, and a fresh unplug and replug is detected reliably.
- **A safety check before every write.** In USB Mass Storage mode, the helpers only touch a path that is a separate filesystem and is formatted as FAT/exFAT, and contains `documents/` and `system/` folders. They refuse `/`, `/System`, and any disk or folder of the Mac. Automatic detection also requires the Kindle marker in `system/version.txt`. In MTP mode, the app passes `--mtp`, so a helper never falls back to some mounted disk. Over MTP, only files directly in the Kindle root are counted or deleted, never files in subfolders.
- **Sparse files for MTP, synced writes for USB drives.** Over MTP, each 512 MB chunk is a sparse temp file created with `O_CREAT | O_EXCL` and `ftruncate()`. It uses almost no space on the Mac while `libmtp` streams the full size to the Kindle. On a mounted Kindle, the helper writes zeros in 1 MiB blocks past the page cache and syncs every 16 MiB, so the progress bar shows data that really reached the Kindle and **Stop** removes the unfinished file within about a second.
- **No half-written files on quit.** Quitting during an operation asks first and stops the helper cleanly before the app exits. Closing the window keeps the operation running.
- **A small, tested protocol.** The helpers report progress as tab-separated `EVENT:` lines (`--machine-output`). Unit tests cover the shared C logic, the USB Mass Storage safety checks, and the Swift event parser, and CI builds and tests every push to `main` and every pull request on macOS.

More detail: [docs/how-it-works.md](docs/how-it-works.md).

## Features

- **Native macOS SwiftUI GUI (`KindleFill.app`)** — lightweight, zero third-party GUI frameworks, native light/dark mode.
- **MTP and USB Mass Storage** — detects the mode automatically and passes the mounted volume to the helpers when needed. Shows the firmware version of USB Mass Storage Kindles (read from `system/version.txt`).
- **Passive USB detection & reconnect tracking** — reads the macOS IORegistry (`VID 0x1949`) every 0.5 s **without opening an MTP session**. For MTP Kindles, KindleFill marks the device as **Reconnect Required** after every action and locks the buttons, so you cannot accidentally hit `"No MTP device found"`. It switches back to **Ready** the instant you unplug and replug USB. USB Mass Storage Kindles stay unlocked between actions.
- **Persistent activity log** — the live Activity Log in the app is also written with timestamps to `~/Library/Logs/KindleFill/kindlefill.log` (opened with the **Log File** button).
- **Completion pop-up & Dock bounce** — alerts you with a summary dialog and Dock notification when Fill, Clean Up, Preview, or Inspect finishes.
- **Conflicting app detection** — for MTP Kindles, warns if OpenMTP, Android File Transfer, MacDroid, or Send to Kindle is running and lets you quit them with one click.
- **Built-in sleep prevention** — uses a macOS `IOPMAssertion` that prevents idle sleep (like `caffeinate -i`) so your Mac stays awake during a fill (about 10 to 20 minutes on a 16 GB Kindle).
- **Resumable filling** — scans existing `FILLER_NNN.dat` files in the Kindle root and continues numbering automatically if USB drops mid-transfer.
- **Configurable free-space target** — presets for `60 MB`, `80 MB (Recommended)`, and `90 MB` (KindleModding recommends 50–90 MB free), plus custom target and chunk sizes (`256 / 512 / 1024 MB`).
- **Safe post-jailbreak cleanup** — preview (dry run) or delete the `FILLER_NNN.dat` files written by KindleFill and downloaded, not yet installed update packages (`update*.bin` / `.partial`) in the Kindle root. Other files, such as `FILLER_notes.txt`, are left alone. The installed firmware is never changed or downgraded.
- **Standalone CLI tools** — `kindlefill`, `kindleclean`, and `kindlels` also work directly from Terminal.

## Requirements

- **macOS 13.0 (Ventura) or newer** (Apple Silicon or Intel)
- **Xcode Command Line Tools** (`xcode-select --install`)
- **`libmtp` via [Homebrew](https://brew.sh)**. The helpers link against it when they are built and load it at run time, also for USB Mass Storage Kindles, so keep it installed:
  ```bash
  brew install libmtp   # or: brew bundle (uses the included Brewfile)
  ```
- A **USB data cable**. With a charge-only cable the Kindle charges but never connects.

## Quick Start

```bash
git clone https://github.com/Jo-ReverseLab/kindle-storage-filler.git
cd kindle-storage-filler

# Build KindleFill.app and the bundled C helpers
make app

# Launch the GUI app
open build/KindleFill.app
```

## Important: Connecting the Kindle

**Unlock the Kindle after plugging it in, and check that it shows its USB screen** — the full-screen message that it is connected to a computer in USB mode. While the Kindle shows its home screen or library instead, macOS cannot access its storage, and KindleFill reports no device or no storage info.

**Only MTP Kindles must be unplugged and replugged after every action.** USB Mass Storage Kindles stay connected for as many actions as you like.

- **MTP Kindles (e.g., Kindle Colorsoft):** replug after every action.
- **USB Mass Storage Kindles (e.g., Paperwhite 11th gen, Kindle 2022):** no replugging. Eject in Finder only before you pull the cable at the end.

In detail:

- **MTP Kindles (e.g., Kindle Colorsoft):** drop their MTP interface after a single session closes. **Unplug and replug the USB cable**:
  1. **Before your first action**, if the Kindle was already plugged in or touched by another MTP app (`OpenMTP`, `Android File Transfer`, `mtp-detect`).
  2. **After every completed action** — Inspect, Preview (Dry Run), Fill Storage, or Clean Up.
  3. **After a cancelled or interrupted transfer** — then wait for the green **Ready** badge and click **Fill Kindle Storage** again (numbering and free space resume automatically).

  KindleFill enforces this: once an action ends, the header switches to **MTP Disconnected — Replug Kindle** and locks the buttons until it detects the fresh unplug → replug transition (via the macOS kernel `IORegistryEntryID`).
- **USB Mass Storage Kindles (e.g., Paperwhite 11th gen, Kindle 2022):** stay mounted under `/Volumes/Kindle`, so **no unplug and replug is needed** between Inspect, Preview, Fill, and Clean Up. **Eject the Kindle in Finder** before you pull the cable.

### Recommended Workflow

1. Quit any other MTP app (`OpenMTP`, `Android File Transfer`, etc.) — KindleFill warns you if one is running.
2. Plug your Kindle in via USB, unlock it, and check that it shows its USB screen. Wait for the green **Ready** badge in KindleFill.
3. Click **Fill Kindle Storage** (default `80 MB` target, `512 MB` chunks). A pop-up notifies you when finished.
4. Eject the Kindle in Finder (USB Mass Storage only), unplug it, and **keep the `FILLER_*.dat` files** on the device until your jailbreak and OTA blocker are active.
5. Afterward, plug the Kindle in again and use **Clean Up → Delete Filler & Update Downloads** (or `./build/kindleclean`) to remove all filler files and downloaded update packages. This never changes or downgrades the installed firmware.

<p align="center">
  <img src="docs/images/cleanup-done.png" alt="KindleFill Clean Up on a Kindle Paperwhite: deleted 27 of 27 filler files, freed 13384 MB, storage back to 13468 MB free" width="560">
</p>

## CLI Usage

All three C tools are built into `build/` when you run `make cli` or `make app`. Without `--mount` or `--mtp`, each tool looks for an MTP Kindle and for a mounted Kindle volume (FAT/exFAT with `documents/`, `system/` and a `system/version.txt` that starts with "Kindle") and uses whichever it finds.

| Tool | Example | Description |
| --- | --- | --- |
| `kindlefill` | `caffeinate -is ./build/kindlefill` | Fills storage until ~80 MB free (`--target-mb`, `--chunk-mb`, `--mount`, `--mtp`, `-m`). |
| `kindleclean` | `./build/kindleclean -n` / `./build/kindleclean` | Dry-run preview (`-n`) or delete `FILLER_NNN.dat` and `update*.bin` / `.partial` files in the Kindle root (`--mount`, `--mtp`, `-m`). |
| `kindlels` | `./build/kindlels [folder]` | Reports storage capacity/free space and lists root or subfolder entries (`--mount`, `--mtp`, `-m`). |

`--mount <path>` targets a mounted Kindle directly, for example `./build/kindlefill --mount /Volumes/Kindle`. `--mtp` uses an MTP Kindle only and never falls back to a mounted volume. `-m` is short for `--machine-output` (structured `EVENT:` lines for the GUI), not for mount.

## How It Works

1. **Find the Kindle:** Over MTP, the helper opens the device once via `LIBMTP_Open_Raw_Device_Uncached()` and reads free space from `device->storage`. On a mounted Kindle, it first checks that the volume really is a Kindle and then reads its free space from the filesystem.
2. **Resume-aware numbering:** Lists only the root folder to find the highest `FILLER_NNN.dat` index and warns about any `update*.bin` files.
3. **Write the chunks (default `512 MiB`):**
   - **MTP:** creates a sparse file in `/tmp` via `open(..., O_CREAT|O_EXCL, 0600)` + `ftruncate()`. On APFS this takes milliseconds and virtually zero local disk blocks, while `libmtp` streams full zero-bytes over USB to allocate real space on the Kindle.
   - **USB Mass Storage:** writes the filler file directly on the Kindle in 1 MiB blocks and syncs every 16 MiB.
4. **Safety margin:** Stops once `remaining <= 8 MB` and reserves `4 MB` on the final chunk, typically leaving **~84 MB free** for an `80 MB` target so filesystem overhead never fills the device to 0 MB.
5. **Clean cancellation:** Pressing **Stop** (or `Ctrl+C` in CLI) aborts the current write and deletes the unfinished file immediately.

Read the full technical walkthrough in [docs/how-it-works.md](docs/how-it-works.md).

### Real-World Run (Kindle Colorsoft 16 GB, 2026-11-27)

Measured with KindleFill 0.1.0 on a nearly empty Kindle Colorsoft (16 GB model, 11,523 MB visible over MTP):

| | |
| --- | --- |
| Free before | 10,908 MB |
| Written | 10,824 MB in 22 filler files (21 × 512 MB + 72 MB) |
| Duration | ~9 minutes (09:36 to 09:45, single MTP session) |
| Throughput | ~20 MB/s (about 27 s per 512 MB file) |
| Free after | **84 MB** (target 80 MB) |

### Real-World Run (Kindle Paperwhite 11th gen 16 GB, 2026-11-28)

Measured over USB Mass Storage on a nearly empty Kindle Paperwhite 11th gen (firmware 5.19.2, 13,830 MB volume):

| | |
| --- | --- |
| Free before | 13,468 MB |
| Written | 13,384 MB in 27 filler files (26 × 512 MB + 72 MB) |
| Duration | ~15 minutes (12:54 to 13:09) |
| Throughput | ~15 MB/s |
| Free after | **84 MB** (target 80 MB) |
| Clean Up | deleted all 27 files, 13,468 MB free again, without replugging |

<p align="center">
  <img src="docs/images/fill-finished.png" alt="KindleFill after filling a Kindle Paperwhite: 84 MB free remaining, 13384 MB written in 27 files" width="560">
</p>

## Development & Testing

```bash
make test    # Runs pure-C unit tests, Swift event parser tests, and CLI smoke tests
make audit   # Checks repo for secrets, sensitive paths, and stray binaries
make lint    # Checks Swift sources with swift-format (bundled with Xcode)
make format  # Formats Swift sources with swift-format
make clean   # Removes build/ artifacts
```

Optional pre-commit hooks block commits that contain secrets or private keys and keep formatting consistent:

```bash
brew install pre-commit
pre-commit install
```

## Troubleshooting

| Exit Code | Symptom | Fix |
| :---: | --- | --- |
| `1` | No Kindle found | Unlock the Kindle and check that it shows its USB screen. Use a data cable. For MTP Kindles, unplug and replug USB and wait for the green **Ready** badge (never run `mtp-detect` first). |
| `2` | Device busy / cannot open | Quit OpenMTP, Android File Transfer, MacDroid, or Image Capture, then replug and retry. |
| `3` | No storage info | Unlock the Kindle and check that it shows its USB screen, then replug. |
| `4` | Invalid option or mount path | Check `--target-mb` / `--chunk-mb`. `--mount` must point to the Kindle volume itself (FAT/exFAT with `documents/` and `system/`), for example `/Volumes/Kindle`. |
| `5` | Transfer interrupted, or files could not be deleted | MTP Kindles: unplug and replug USB and wait for **Ready**. USB Mass Storage Kindles: check that the volume is still mounted. Then run the action again — a fill resumes its numbering automatically. |

Every session is also logged to `~/Library/Logs/KindleFill/kindlefill.log`. Some Kindles (such as the Colorsoft) include their serial number in the USB device name; KindleFill removes it before showing or logging the name, so screenshots and logs can be shared.

## Contributing

Bug reports and pull requests are welcome. Please read the [contributing guide](https://github.com/Jo-ReverseLab/.github/blob/main/CONTRIBUTING.md) first, and report security issues privately as described in the [security policy](https://github.com/Jo-ReverseLab/.github/blob/main/SECURITY.md).

## License

[MIT](LICENSE) © 2026 Jo-ReverseLab

Not affiliated with or endorsed by Amazon. Kindle, Kindle Paperwhite, and Kindle Colorsoft are trademarks of Amazon.com, Inc. or its affiliates.
