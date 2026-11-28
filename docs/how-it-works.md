# How KindleFill Works

This document explains the architecture of `kindle-mtp-filler`, why it uses a single-session C backend with a native SwiftUI GUI, how automatic USB disconnect/replug detection works, and each phase of the fill process.

## Architecture Overview

```text
KindleFill.app (SwiftUI + AppKit + IOKit)
  ├── Passive USB Monitor (IORegistry VID 0x1949 + IORegistryEntryID — zero MTP sessions)
  ├── Automatic Post-Session Replug Guard (locks actions until USB unplug -> replug)
  ├── Completion Pop-up & Dock Attention Notification
  ├── Conflicting App Check (OpenMTP, Android File Transfer, MacDroid, Send to Kindle)
  ├── Sleep Inhibitor (IOKit IOPMAssertion — native caffeinate -is)
  └── Bundled C Helpers (Contents/Helpers/)
        ├── kindlefill   -> Single MTP session: fill storage to ~target_mb free
        ├── kindleclean  -> Single MTP session: remove FILLER_* & update*.bin
        └── kindlels     -> Single MTP session: inspect storage & root files
```

### Why keep the MTP logic in separate C helpers?

1. **Clean cancellation:** `libmtp` transfer calls (`LIBMTP_Send_File_From_File`) block synchronously on USB I/O. Running them in a dedicated C worker process lets the GUI remain responsive and cleanly signal `SIGTERM` on cancel, which interrupts `libmtp`'s progress callback and removes any temporary file in `/tmp`.
2. **Standalone CLI usability:** Every helper works directly from Terminal without the GUI.
3. **Minimal dependencies:** Only standard macOS system frameworks (SwiftUI, AppKit, IOKit) plus Homebrew's `libmtp`.

## Single-Session USB Lifecycle & Automatic Replug Detection

Kindles from the 11th generation onward (including the Kindle Colorsoft) drop their MTP endpoint once an MTP session closes, even while macOS still lists the parent USB device in IORegistry.

To prevent accidental `"No MTP device found"` errors:

1. **Passive scanning only:** `PassiveUSBScanner` queries `IOUSBHostDevice` in the macOS IORegistry every 0.5 seconds for Amazon's vendor ID (`0x1949`) and reads each device's kernel `IORegistryEntryID` (`IORegistryEntryGetRegistryEntryID`). It never opens a USB interface or MTP session.
2. **Automatic disconnect state after every action:** As soon as any MTP session ends (Fill, Clean Up, Dry Run, Inspect, Cancel, or Error), `AppViewModel` transitions immediately to `.replugRequired`, updates the status header from green to orange (**MTP Disconnected — Replug Kindle**), and disables MTP action buttons.
3. **Automatic unlock on reconnect:** Once the user unplugs the cable (`found == nil`), the header updates to **Kindle Unplugged — Plug Back In**. The moment the Kindle is plugged back in (or re-enumerates with a new `IORegistryEntryID`), `AppViewModel` automatically switches back to `.ready` (green) and unlocks all actions with zero manual clicking.

## Step-by-Step Fill Flow (`mtp-core/kindlefill.c`)

1. **Initialize & Detect:** Calls `LIBMTP_Init()` and retries `LIBMTP_Detect_Raw_Devices()` up to 8 times (2 seconds apart) to give the Kindle time to enumerate on USB.
2. **Open Uncached Session:** Opens `raw[0]` via `LIBMTP_Open_Raw_Device_Uncached()`, avoiding unnecessary full-tree caching overhead.
3. **Read Storage Capacity:** Inspects `device->storage->FreeSpaceInBytes` and converts it to MiB (`bytes / 1048576`).
4. **Scan Root for Existing Fillers:** Calls `LIBMTP_Get_Files_And_Folders(device, storage_id, 0)` to find the highest `FILLER_NNN.dat` index so interrupted runs resume seamlessly without overwriting files. Also checks for leftover `update*.bin` / `.partial` files.
5. **Compute Safe Chunks (`kf_next_chunk_mb`):**
   - Stops once `remaining <= 8 MB` (where `remaining = free_mb - target_free_mb`).
   - Otherwise writes `min(chunk_mb, remaining - 4)`.
   - Real run on a Kindle Colorsoft with `10,908 MB` free and `target = 80 MB`: 21 chunks of `512 MB` + 1 final chunk of `72 MB` = `10,824 MB` written -> **`84 MB` free** remaining.
6. **Create Sparse Temp File (`kf_make_holey_file`):**
   - Opens `/tmp/kindlefill_<pid>_FILLER_NNN.dat` with `O_CREAT | O_EXCL | O_WRONLY` (`0600`) to prevent symlink races.
   - Calls `ftruncate(fd, bytes)` to set the exact file size in a single syscall without allocating real disk blocks on APFS.
   - When `libmtp` reads the file, macOS streams zero bytes over USB, allocating real storage on the Kindle.
7. **Stream & Clean Up:** Calls `LIBMTP_Send_File_From_File()` with a progress callback (emitting tab-separated `EVENT:` lines in `--machine-output` mode) and immediately `unlink()`s the temp file after each chunk.
8. **Release Session:** Closes the single MTP session cleanly with `LIBMTP_Release_Device()`.
