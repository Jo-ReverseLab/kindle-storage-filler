// test_event_parser.swift - Unit tests for WorkerEventParser (Swift <-> C protocol).
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import Foundation

@main
struct EventParserTests {
  static func expect(_ condition: Bool, _ msg: String) {
    if !condition {
      fputs("FAIL: \(msg)\n", stderr)
      exit(1)
    }
  }

  static func main() {
    // 1. Detecting
    expect(
      WorkerEventParser.parse(line: "EVENT:DETECTING\tattempt=3\tmax=8") == .detecting(attempt: 3, maxAttempts: 8),
      "detecting parse"
    )

    // 2. Device name containing spaces
    expect(
      WorkerEventParser.parse(line: "EVENT:DEVICE\tmodel=Kindle Colorsoft Signature Edition")
        == .device(model: "Kindle Colorsoft Signature Edition"),
      "device model with spaces"
    )

    // 3. Storage
    expect(
      WorkerEventParser.parse(line: "EVENT:STORAGE\tphase=before\tid=0x00010001\tfree_mb=11200\tmax_mb=12288")
        == .storage(phase: "before", id: "0x00010001", freeMB: 11200, maxMB: 12288),
      "storage parse"
    )

    // 4. Scan & Plan
    expect(
      WorkerEventParser.parse(line: "EVENT:SCAN_RESULT\texisting_fillers=4\tmax_filler_num=4\tupdate_files=1")
        == .scanResult(existingFillers: 4, maxFillerNum: 4, updateFiles: 1),
      "scan_result parse"
    )
    expect(
      WorkerEventParser.parse(line: "EVENT:PLAN\ttarget_mb=80\tchunk_mb=512\tto_write_mb=11116")
        == .plan(targetMB: 80, chunkMB: 512, toWriteMB: 11116),
      "plan parse"
    )

    // 5. Chunk start / progress / done / fill done
    expect(
      WorkerEventParser.parse(line: "EVENT:CHUNK_START\tindex=1\tfilename=FILLER_001.dat\tsize_mb=512")
        == .chunkStart(index: 1, filename: "FILLER_001.dat", sizeMB: 512),
      "chunk_start parse"
    )
    expect(
      WorkerEventParser.parse(
        line: "EVENT:CHUNK_PROGRESS\tindex=1\tpct=50\tsent_bytes=268435456\ttotal_bytes=536870912")
        == .chunkProgress(index: 1, pct: 50, sentBytes: 268_435_456, totalBytes: 536_870_912),
      "chunk_progress parse"
    )
    expect(
      WorkerEventParser.parse(
        line:
          "EVENT:CHUNK_DONE\tindex=22\tfilename=FILLER_022.dat\titem_id=42\tsize_mb=364\tremaining_mb=4\tcopied_mb=11116"
      )
        == .chunkDone(index: 22, filename: "FILLER_022.dat", itemID: 42, sizeMB: 364, remainingMB: 4, copiedMB: 11116),
      "chunk_done parse"
    )
    expect(
      WorkerEventParser.parse(line: "EVENT:DONE\tfinal_free_mb=84\ttarget_mb=80\tcopied_mb=11116\tchunks_written=22")
        == .fillDone(finalFreeMB: 84, targetMB: 80, copiedMB: 11116, chunksWritten: 22),
      "done parse"
    )

    // 6. Clean events & filenames with spaces
    expect(
      WorkerEventParser.parse(
        line: "EVENT:ENTRY\tfilename=My Favorite Book.azw3\titem_id=77\tsize_bytes=204800\tkind=other")
        == .entry(filename: "My Favorite Book.azw3", itemID: 77, sizeBytes: 204_800, kind: .other),
      "entry with spaces"
    )
    expect(
      WorkerEventParser.parse(
        line: "EVENT:FILE_FOUND\tfilename=update.bin.tmp.partial\titem_id=99\tsize_bytes=1048576\tkind=update")
        == .fileFound(filename: "update.bin.tmp.partial", itemID: 99, sizeBytes: 1_048_576, kind: .update),
      "file_found parse"
    )
    expect(
      WorkerEventParser.parse(
        line: "EVENT:FILE_DELETED\tfilename=FILLER_001.dat\titem_id=12\tok=1\tsize_bytes=536870912")
        == .fileDeleted(filename: "FILLER_001.dat", itemID: 12, ok: true, sizeBytes: 536_870_912),
      "file_deleted parse"
    )
    expect(
      WorkerEventParser.parse(
        line: "EVENT:CLEAN_DONE\tdry_run=0\tmatched=22\tdeleted=22\tfailed=0\tmatched_mb=11116\tfreed_mb=11116")
        == .cleanDone(dryRun: false, matched: 22, deleted: 22, failed: 0, matchedMB: 11116, freedMB: 11116),
      "clean_done parse"
    )

    // 7. Error with spaces & Cancelled & Non-event ignored
    expect(
      WorkerEventParser.parse(line: "EVENT:ERROR\tcode=5\tmessage=Transfer failed. Unplug and replug.")
        == .error(code: 5, message: "Transfer failed. Unplug and replug."),
      "error parse"
    )
    expect(
      WorkerEventParser.parse(line: "EVENT:CANCELLED\ttemp_cleaned=1") == .cancelled,
      "cancelled parse"
    )
    expect(
      WorkerEventParser.parse(line: "Random stderr text") == nil,
      "non-event ignored"
    )

    // 8. UMS storage event & USB transport models
    expect(
      WorkerEventParser.parse(line: "EVENT:STORAGE\tid=ums\tfree_mb=13469\tmax_mb=13830")
        == .storage(phase: nil, id: "ums", freeMB: 13469, maxMB: 13830),
      "ums storage parse"
    )
    let umsKindle = DetectedUSBKindle(
      productName: "Internal Storage",
      vendorID: 0x1949,
      productID: 0x0324,
      locationID: 1,
      registryEntryID: 42,
      transport: .usbMassStorage(mountPath: "/Volumes/Kindle"),
      firmwareVersion: "Kindle 5.19.2 (467076 040)"
    )
    expect(umsKindle.transport.isUMS == true, "ums transport flag")
    expect(umsKindle.transport.mountPath == "/Volumes/Kindle", "ums mount path")
    expect(umsKindle.displayName == "Kindle 5.19.2 (467076 040)", "ums display name with firmware")
    expect(DeviceConnectionState.ready(umsKindle).isUMS == true, "connection state isUMS")

    let umsFallback = DetectedUSBKindle(
      productName: "Internal Storage",
      vendorID: 0x1949,
      productID: 0x0324,
      locationID: 1,
      registryEntryID: 43,
      transport: .usbMassStorage(mountPath: nil),
      firmwareVersion: nil
    )
    expect(umsFallback.displayName == "Kindle (USB Mass Storage)", "ums display fallback")

    // Serial numbers never reach the UI or log (fake serials, not from a real device)
    expect(
      DetectedUSBKindle.removingSerial(from: "Kindle Colorsoft AB12CD34EF567890", serial: "AB12CD34EF567890")
        == "Kindle Colorsoft", "strip reported serial")
    expect(
      DetectedUSBKindle.removingSerial(from: "Kindle Colorsoft ZX98YW76VU543210") == "Kindle Colorsoft",
      "strip serial-like word without reported serial")
    expect(
      DetectedUSBKindle.removingSerial(from: "Kindle 5.19.2 (467076 040)") == "Kindle 5.19.2 (467076 040)",
      "firmware label unchanged")
    expect(DetectedUSBKindle.removingSerial(from: "Internal Storage") == "Internal Storage", "plain name unchanged")
    expect(DetectedUSBKindle.removingSerial(from: "AB12CD34EF567890") == "Kindle", "serial-only name falls back")

    print("All Swift WorkerEventParser unit tests passed.")
  }
}
