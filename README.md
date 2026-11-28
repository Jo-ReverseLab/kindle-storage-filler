# kindle-mtp-filler (KindleFill)

Native macOS GUI app and single-session MTP CLI tools to fill modern Kindle storage down to ~80 MB free before jailbreaking — preventing automatic over-the-air (OTA) firmware updates — and cleanly remove filler files afterward.

[![Build](https://github.com/Jo-ReverseLab/kindle-mtp-filler/actions/workflows/build.yml/badge.svg)](https://github.com/Jo-ReverseLab/kindle-mtp-filler/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
![Platform: macOS 13+](https://img.shields.io/badge/platform-macOS%2013%2B-lightgrey)

<p align="center">
  <img src="docs/images/fill-in-progress.png" alt="KindleFill filling a Kindle Colorsoft: writing FILLER_003.dat at 20.1 MB/s with live progress and Activity Log" width="680">
</p>

> **Warning:** Modifying your Kindle or jailbreaking it goes against Amazon's terms of use and carries a small risk of bricking your device. This software is provided as-is without warranty (see [LICENSE](LICENSE)). Always check current instructions on [kindlemodding.org](https://kindlemodding.org/jailbreaking/prevent-auto-update/).

## Why this exists

Kindles from the **11th generation onward** (including the **Kindle Colorsoft**) connect over **MTP** (*Media Transfer Protocol*) instead of USB mass storage.

- Standard filler scripts that write to a mounted USB drive do not work on MTP Kindles.
- Standard `libmtp` CLI commands (`mtp-detect`, `mtp-files`, `mtp-sendfile`, `mtp-rm`) open a new MTP session per command. On the Kindle Colorsoft, the device drops its MTP connection as soon as the first session closes and must be unplugged and replugged before another session will work.

**KindleFill** solves this by performing each operation (**Fill**, **Clean Up**, **Preview**, or **Inspect**) inside **one continuous MTP session**, using sparse temporary files on macOS so no local disk space is wasted.

## Under the hood

- **One C helper process per action.** `libmtp` transfers block on USB I/O. Running them in `kindlefill`, `kindleclean`, or `kindlels` keeps the SwiftUI app responsive, and **Stop** sends `SIGTERM` so the helper aborts the transfer and deletes its temporary file.
- **USB detection without touching MTP.** The app polls the macOS IORegistry for Amazon's vendor ID (`0x1949`) and the kernel `IORegistryEntryID`. It never opens an MTP session, so the Kindle's single usable session stays free, and a fresh unplug and replug is detected reliably.
- **Sparse files instead of real data.** Each 512 MB chunk is a sparse file created with `O_CREAT | O_EXCL` and `ftruncate()`. It uses almost no space on the Mac while `libmtp` streams the full size to the Kindle.
- **A small, tested protocol.** The helpers report progress as tab-separated `EVENT:` lines (`--machine-output`). Unit tests cover the shared C logic and the Swift event parser, and CI builds and tests every push to `main` and every pull request on macOS.

More detail: [docs/how-it-works.md](docs/how-it-works.md).

## Features

- **Native macOS SwiftUI GUI (`KindleFill.app`)** — lightweight, zero third-party GUI frameworks, native light/dark mode.
- **Passive USB detection & automatic reconnect tracking** — reads the macOS IORegistry (`VID 0x1949`) every 0.5 s **without opening an MTP session**. After any action ends, KindleFill automatically marks the device as **Reconnect Required** and locks action buttons so you cannot accidentally hit `"No MTP device found"` — then automatically switches back to **Ready** the instant you unplug and replug USB.
- **Completion pop-up & Dock bounce** — alerts you with a summary dialog and Dock notification when Fill, Clean Up, Preview, or Inspect finishes.
- **Conflicting app detection** — warns if OpenMTP, Android File Transfer, MacDroid, or Send to Kindle is running and lets you quit them with one click.
- **Built-in sleep prevention** — uses macOS `IOPMAssertion` (equivalent to `caffeinate -is`) so your Mac stays awake during a ~10-minute fill.
- **Resumable single-session filling** — scans existing `FILLER_NNN.dat` files in the Kindle root and continues numbering automatically if USB drops mid-transfer.
- **Configurable free-space target** — presets for `60 MB`, `80 MB (Recommended)`, and `90 MB` (KindleModding recommends 50–90 MB free), plus custom target and chunk sizes (`256 / 512 / 1024 MB`).
- **Safe post-jailbreak cleanup** — preview (dry run) or delete all `FILLER_*.dat` files and leftover `update*.bin` / `.partial` files in one session.
- **Standalone CLI tools** — `kindlefill`, `kindleclean`, and `kindlels` also work directly from Terminal.

## Requirements

- **macOS 13.0 (Ventura) or newer** (Apple Silicon or Intel)
- **Xcode Command Line Tools** (`xcode-select --install`)
- **`libmtp` via [Homebrew](https://brew.sh)**:
  ```bash
  brew install libmtp   # or: brew bundle (uses the included Brewfile)
  ```

## Quick Start

```bash
git clone https://github.com/Jo-ReverseLab/kindle-mtp-filler.git
cd kindle-mtp-filler

# Build KindleFill.app and the bundled C MTP helpers
make app

# Launch the GUI app
open build/KindleFill.app
```

## Important: When to Unplug & Replug USB

Modern MTP Kindles (11th gen+, especially **Kindle Colorsoft**) drop their MTP interface after a single session closes. You must **unplug and replug the USB cable**:

1. **Before your first action** — if the Kindle was already plugged in or touched by another MTP app (`OpenMTP`, `Android File Transfer`, `mtp-detect`).
2. **After every completed action** — after **Inspect**, **Preview (Dry Run)**, **Fill Storage**, or **Clean Up**, before starting another action.
3. **After a cancelled or interrupted transfer** — replug USB, wait for the green **Ready** badge, and click **Fill Kindle Storage** again (numbering and free space resume automatically).

KindleFill enforces this automatically: once an action ends, the header switches to **MTP Disconnected — Replug Kindle** and locks the buttons until it detects the fresh unplug → replug transition (via macOS kernel `IORegistryEntryID`).

### Recommended Workflow

1. Quit any other MTP app (`OpenMTP`, `Android File Transfer`, etc.) — KindleFill warns you if one is running.
2. Plug your Kindle in via USB and unlock the screen. Wait for the green **Ready** badge.
3. Click **Fill Kindle Storage** (default `80 MB` target, `512 MB` chunks). A pop-up notifies you when finished.
4. Unplug the Kindle and **keep the `FILLER_*.dat` files** on the device until your jailbreak and OTA blocker are active.
5. Afterward, replug the Kindle and use **Clean Up → Delete Filler & Updates** (or `./build/kindleclean`) to remove all filler and leftover update files.

## CLI Usage

All three C tools are built into `build/` when you run `make cli` or `make app`:

| Tool | Example | Description |
| --- | --- | --- |
| `kindlefill` | `caffeinate -is ./build/kindlefill` | Fills storage in one MTP session until ~80 MB free (`--target-mb`, `--chunk-mb`, `-m`). |
| `kindleclean` | `./build/kindleclean -n` / `./build/kindleclean` | Dry-run preview (`-n`) or delete all `FILLER_*` and `update*.bin` / `.partial` files. |
| `kindlels` | `./build/kindlels [folder]` | Reports storage capacity/free space and lists root or subfolder entries. |

## How It Works

1. **Single MTP session:** Opens the device once via `LIBMTP_Open_Raw_Device_Uncached()` and reads free space from `device->storage`.
2. **Resume-aware numbering:** Lists root entries (`parent_id = 0`) to find the highest `FILLER_NNN.dat` index and warns about any `update*.bin` files.
3. **Zero-waste sparse chunks:** For each chunk (default `512 MiB`), creates a sparse file in `/tmp` via `open(..., O_CREAT|O_EXCL, 0600)` + `ftruncate()`. On APFS this takes milliseconds and virtually zero local disk blocks, while `libmtp` streams full zero-bytes over USB to allocate real space on the Kindle.
4. **Safety margin:** Stops once `remaining <= 8 MB` and reserves `4 MB` on the final chunk, typically leaving **~84 MB free** for an `80 MB` target so filesystem overhead never fills the device to 0 MB.
5. **Clean cancellation:** Pressing **Stop** (or `Ctrl+C` in CLI) interrupts `libmtp`'s progress callback and deletes the temporary file immediately.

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

<p align="center">
  <img src="docs/images/fill-finished.png" alt="KindleFill after the run: 84 MB free of 11.25 GB, 10824 MB written in 22 files" width="560">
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
| `1` | No MTP device found | Unplug and replug USB, unlock the Kindle, and wait for the green **Ready** badge (never run `mtp-detect` first). |
| `2` | Device busy / cannot open | Quit OpenMTP, Android File Transfer, MacDroid, or Image Capture, then replug and retry. |
| `3` | No storage info | Unlock the Kindle screen and ensure it is in USB/MTP mode, then replug. |
| `5` | Transfer interrupted | Unplug and replug USB, wait for **Ready**, and click **Fill Kindle Storage** again — numbering resumes automatically. |

## Contributing

Bug reports and pull requests are welcome. Please read the [contributing guide](https://github.com/Jo-ReverseLab/.github/blob/main/CONTRIBUTING.md) first, and report security issues privately as described in the [security policy](https://github.com/Jo-ReverseLab/.github/blob/main/SECURITY.md).

## License

[MIT](LICENSE) © 2026 Jo-ReverseLab

Not affiliated with or endorsed by Amazon. Kindle and Kindle Colorsoft are trademarks of Amazon.com, Inc. or its affiliates.
