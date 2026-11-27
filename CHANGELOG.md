# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-11-27

### Added
- Native macOS SwiftUI application (`KindleFill.app`) with Fill, Clean Up, and Inspect tabs.
- Passive macOS IORegistry USB detection (`VID 0x1949` + kernel `IORegistryEntryID`) with automatic post-session disconnect lock and auto-unlock upon USB unplug/replug.
- Native completion pop-up alerts and Dock attention notifications when operations finish.
- Conflicting MTP app detection (OpenMTP, Android File Transfer, MacDroid, Send to Kindle) with one-click quit.
- Built-in macOS sleep prevention (`IOPMAssertion`, equivalent to `caffeinate -is`).
- Single-session C MTP tools (`kindlefill`, `kindleclean`, `kindlels`) with structured `--machine-output` events, configurable `--target-mb` and `--chunk-mb`, and clean `SIGINT`/`SIGTERM` cancellation.
- Pure-C shared helper module (`mtp-core/kindle_common.h`) and unit test suite (`tests/test_kindle_common.c`).
- Programmatic build-time `.icns` icon generator (`scripts/generate_icon.swift`) and automated privacy/hygiene audit script (`scripts/audit.py`).
- Resizable split between the active pane and the Activity Log, with a persisted divider position; Clean Up and Inspect scroll when the window is too short.
- GitHub Actions macOS build and test workflow.
- `Brewfile` for installing the `libmtp` build dependency with `brew bundle`.
- App screenshots in the README.
- `make lint` / `make format` targets (swift-format) and pre-commit hooks for secret scanning, private keys and file hygiene.

### Security
- Release builds only look for the bundled helper tools inside the app bundle and next to the executable, never in the current working directory.

[Unreleased]: https://github.com/Jo-ReverseLab/kindle-mtp-filler/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/Jo-ReverseLab/kindle-mtp-filler/releases/tag/v0.1.0
