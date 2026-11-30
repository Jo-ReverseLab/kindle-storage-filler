# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- OpenSSF Scorecard workflow and badge, and a project `SECURITY.md`.

### Changed
- `scripts/audit.py` reports only the file and line of a privacy finding, never the matched text, so CI logs cannot repeat the data being flagged.
- The Scorecard workflow pins `github/codeql-action/upload-sarif` to a commit SHA.

### Fixed
- Swift event parser split into small typed accessors so it compiles within the type-checker limit on GitHub's macOS runners.

## [0.1.0] - 2026-11-28

### Added
- Native macOS SwiftUI application (`KindleFill.app`) with Fill, Clean Up, and Inspect tabs.
- Passive macOS IORegistry USB detection (`VID 0x1949` + kernel `IORegistryEntryID`) with automatic post-session disconnect lock and auto-unlock upon USB unplug/replug.
- Native completion pop-up alerts and Dock attention notifications when operations finish.
- Conflicting MTP app detection (OpenMTP, Android File Transfer, MacDroid, Send to Kindle) with one-click quit.
- Built-in macOS sleep prevention (`IOPMAssertion` against idle sleep, like `caffeinate -i`).
- C tools (`kindlefill`, `kindleclean`, `kindlels`) using one MTP session per run with structured `--machine-output` events, configurable `--target-mb` and `--chunk-mb`, and clean `SIGINT`/`SIGTERM` cancellation.
- Pure-C shared helper module (`mtp-core/kindle_common.h`) and unit test suite (`tests/test_kindle_common.c`).
- Programmatic build-time `.icns` icon generator (`scripts/generate_icon.swift`) and automated privacy/hygiene audit script (`scripts/audit.py`).
- Resizable split between the active pane and the Activity Log, with a persisted divider position; Clean Up and Inspect scroll when the window is too short.
- GitHub Actions macOS build and test workflow.
- `Brewfile` for installing the `libmtp` build dependency with `brew bundle`.
- App screenshots in the README.
- `make lint` / `make format` targets (swift-format) and pre-commit hooks for secret scanning, private keys and file hygiene.
- Full **USB Mass Storage (UMS)** support alongside MTP across `KindleFill.app` and all three C CLI tools (`kindlefill`, `kindleclean`, `kindlels`), enabling Kindles that mount under `/Volumes/Kindle`. Tested on Kindle Paperwhite 11th generation (firmware 5.19.2) and Kindle 11th generation 2022 (firmware 5.19.2.0.1).
- New `mtp-core/kindle_ums.h` module with strict Kindle mount validation (`documents/` + `system/` on a separate filesystem), auto-discovery via `getfsstat()`, `--mount <path>` CLI option, and 1 MiB streaming FAT32 filler writes with `fsync()` and clean `SIGTERM` cancellation.
- Passive IORegistry transport detection (`MTP` vs `USB DRIVE`) in `USBDeviceMonitor.swift`, firmware version readout from `system/version.txt`, and skipping the MTP replug-lock and MTP conflicting-app banner when a UMS Kindle is connected.
- Persistent session logging to `~/Library/Logs/KindleFill/kindlefill.log` with a **Log File** button in the Activity Log header.
- Unit and CLI validation tests for UMS mount safety, label reading, chunk writing, and cancellation cleanup.
- "Tested devices" table in the README (Kindle Colorsoft, Kindle Paperwhite 11th generation, Kindle 11th generation 2022) and a note that the Kindle must be unlocked and show its USB screen.
- **Delete Filler & Update Downloads** cleanup that removes only filler files and downloaded, not yet installed update packages; it never changes or downgrades the installed firmware.
- `--mtp` option for all three tools; the app passes it in MTP mode so a helper never falls back to a mounted volume.
- Quitting during an operation asks for confirmation and stops the helper cleanly before the app exits; closing the window keeps the operation running.
- Log file rotation (`kindlefill.log.1` after 1 MB) and `make lint` in CI.
- The storage bar is cleared when a different Kindle is connected, so it never shows the previous device's numbers.

### Security
- Device serial numbers that some Kindles (e.g. the Colorsoft) put into their USB device name are removed before the name is shown in the app or written to the log.
- Release builds only look for the bundled helper tools inside the app bundle and next to the executable, never in the current working directory.
- USB Mass Storage targets must be a separate FAT/exFAT volume with `documents/` and `system/`; automatic detection also requires the Kindle marker in `system/version.txt`, so a disk of the Mac or an ordinary USB stick is never filled or cleaned by mistake.
- Over MTP, only files directly in the Kindle root are counted or deleted (root listing via `LIBMTP_FILES_AND_FOLDERS_ROOT`), and cleanup only matches the exact `FILLER_NNN.dat` names written by KindleFill.

[Unreleased]: https://github.com/Jo-ReverseLab/kindle-storage-filler/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/Jo-ReverseLab/kindle-storage-filler/releases/tag/v0.1.0
