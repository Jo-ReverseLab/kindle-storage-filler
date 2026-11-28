# How KindleFill Works

This document explains the architecture of `kindle-storage-filler`, why it uses C helper processes with a native SwiftUI GUI, how it tells MTP and USB Mass Storage Kindles apart, how automatic USB disconnect/replug detection works, and each phase of the fill process.

## Architecture Overview

```text
KindleFill.app (SwiftUI + AppKit + IOKit)
  ├── Passive USB Monitor (IORegistry VID 0x1949 + IORegistryEntryID — zero MTP sessions)
  │     └── Transport detection: MTP or USB Mass Storage (bInterfaceClass 8 -> /Volumes/<name>)
  ├── Automatic Post-Session Replug Guard (MTP only: locks actions until USB unplug -> replug)
  ├── Persistent Log (~/Library/Logs/KindleFill/kindlefill.log)
  ├── Completion Pop-up & Dock Attention Notification
  ├── Conflicting App Check (OpenMTP, Android File Transfer, MacDroid, Send to Kindle)
  ├── Sleep Inhibitor (IOKit IOPMAssertion against idle sleep, like caffeinate -i)
  └── Bundled C Helpers (Contents/Helpers/)
        ├── kindlefill   -> Fill storage to ~target_mb free (one MTP session, or --mount <volume>)
        ├── kindleclean  -> Remove FILLER_* & update*.bin (one MTP session, or --mount <volume>)
        └── kindlels     -> Inspect storage & root files (one MTP session, or --mount <volume>)
```

### Why keep the device logic in separate C helpers?

1. **Clean cancellation:** `libmtp` transfer calls (`LIBMTP_Send_File_From_File`) block synchronously on USB I/O. Running them in a dedicated C worker process lets the GUI remain responsive and cleanly signal `SIGTERM` on cancel, which interrupts `libmtp`'s progress callback and removes any temporary file in `/tmp`.
2. **Standalone CLI usability:** Every helper works directly from Terminal without the GUI.
3. **Minimal dependencies:** Only standard macOS system frameworks (SwiftUI, AppKit, IOKit) plus Homebrew's `libmtp`. The USB Mass Storage path (`mtp-core/kindle_ums.h`) uses only POSIX file APIs.

## Dual Transport Support: MTP & USB Mass Storage (UMS)

Kindle devices connect to macOS using one of two USB protocols, depending on the model. Tested so far: Kindle Colorsoft (MTP), Kindle Paperwhite 11th gen and Kindle 11th gen 2022 (both USB Mass Storage, firmware 5.19.2 / 5.19.2.0.1). In both modes, the Kindle must be unlocked and show its USB screen; otherwise macOS cannot reach its storage.

1. **MTP (e.g., Kindle Colorsoft):** drop their MTP endpoint once a session closes, even while macOS still lists the parent USB device in IORegistry.
   - `PassiveUSBScanner` queries `IOUSBHostDevice` (`VID 0x1949`) every 0.5 seconds without opening any USB interface or MTP session.
   - After any MTP action ends, `AppViewModel` transitions to `.replugRequired` until the user unplugs and replugs USB (detected via `IORegistryEntryID`).
2. **USB Mass Storage (e.g., Kindle Paperwhite 11th gen, Kindle 11th gen 2022):** expose `bInterfaceClass == 8` (Mass Storage) and mount as FAT32 under `/Volumes/Kindle`.
   - `PassiveUSBScanner` inspects child IORegistry nodes (`bInterfaceClass == 8` and `IOMedia` `BSD Name`) and resolves the mounted `/Volumes/` path via `getfsstat()`, reading optional firmware info from `system/version.txt`.
   - The GUI passes `--mount /Volumes/Kindle` directly to the C helpers (`kindle_ums.h`), which validate that the target is a separate filesystem containing `documents/` and `system/` before performing any read, write, or delete.
   - Because FAT volumes do not support sparse files, `kf_ums_write_filler_file()` writes 1 MiB zero buffers past the page cache (`F_NOCACHE`) and syncs every 16 MiB, so progress follows the data that really reached the Kindle and cancellation is quick. No unplug/replug is needed between actions.
   - In MTP mode the GUI passes `--mtp`, so the helpers never fall back to a mounted volume. Automatic volume detection (CLI without `--mount` or `--mtp`) only considers FAT/exFAT volumes under `/Volumes/` that pass the same check and whose `system/version.txt` starts with "Kindle".

## Step-by-Step Fill Flow over MTP (`mtp-core/kindlefill.c`)

1. **Initialize & Detect:** Calls `LIBMTP_Init()` and retries `LIBMTP_Detect_Raw_Devices()` up to 8 times (2 seconds apart) to give the Kindle time to enumerate on USB. On each attempt it also looks for a mounted Kindle volume (`kf_find_kindle_mount()`); if it finds one, it switches to the USB Mass Storage flow below.
2. **Open Uncached Session:** Opens `raw[0]` via `LIBMTP_Open_Raw_Device_Uncached()`, avoiding unnecessary full-tree caching overhead.
3. **Read Storage Capacity:** Inspects `device->storage->FreeSpaceInBytes` and converts it to MiB (`bytes / 1048576`).
4. **Scan Root for Existing Fillers:** `kf_mtp_list_root()` calls `LIBMTP_Get_Files_And_Folders()` with `LIBMTP_FILES_AND_FOLDERS_ROOT` (in MTP, parent `0` would mean every object on the storage) and keeps only entries whose parent is the root. It finds the highest `FILLER_NNN.dat` index so interrupted runs resume without overwriting files, and checks for leftover `update*.bin` / `.partial` files.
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

## Fill Flow over USB Mass Storage (`run_ums_fill()` in `mtp-core/kindlefill.c`)

1. **Validate the mount:** `kf_validate_kindle_mount()` accepts only an absolute path that is not `/` or `/System`, lies on a different filesystem than `/`, and is formatted as FAT/exFAT, and contains `documents/` and `system/` folders. Names are matched case-insensitively like FAT, because Kindles report `system` or `System` depending on model and firmware. The GUI passes the mounted path with `--mount`; the CLI finds it with `getfsstat()` when `--mount` is omitted, considering only FAT/exFAT volumes whose `system/version.txt` starts with "Kindle".
2. **Read storage:** Free and total space come from `statvfs()` on the mounted volume.
3. **Scan the root:** Finds the highest `FILLER_NNN.dat` index and counts leftover `update*.bin` / `.partial` files, as in the MTP flow.
4. **Compute chunks:** Uses the same `kf_next_chunk_mb()` rules as the MTP flow.
5. **Write each file:** `kf_ums_write_filler_file()` writes 1 MiB zero buffers directly to the Kindle, bypassing the page cache, and calls `fsync()` every 16 MiB before reporting progress. FAT volumes have no sparse files, so every byte is really written. On `SIGTERM` or `SIGINT`, the unfinished file is deleted before the helper exits; a file that was already complete is kept and counted.
6. **Report the result:** Re-reads free space with `statvfs()` after the run. `kindleclean` does the same after deleting, so the app shows the new free space at once.
