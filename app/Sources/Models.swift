// Models.swift - Core types and structured event parser for KindleFill GUI.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import Foundation

enum AppTab: String, CaseIterable, Identifiable {
  case fill = "Fill Storage"
  case clean = "Clean Up"
  case inspect = "Inspect"

  var id: String { rawValue }
}

enum WorkerAction: Equatable {
  case fill(targetMB: Int, chunkMB: Int)
  case clean(dryRun: Bool)
  case inspect

  var displayTitle: String {
    switch self {
    case .fill: return "Filling Kindle Storage"
    case .clean(let dryRun): return dryRun ? "Previewing Cleanup" : "Cleaning Filler & Update Downloads"
    case .inspect: return "Inspecting Kindle Storage"
    }
  }
}

struct StorageSnapshot: Equatable {
  let id: String
  var freeMB: Int
  let maxMB: Int

  var usedMB: Int { max(0, maxMB - freeMB) }
  var usedFraction: Double {
    guard maxMB > 0 else { return 0 }
    return min(1.0, max(0.0, Double(usedMB) / Double(maxMB)))
  }

  static func formatMB(_ mb: Int) -> String {
    if mb >= 1024 {
      return String(format: "%.2f GB (%d MB)", Double(mb) / 1024.0, mb)
    }
    return "\(mb) MB"
  }
}

enum DeviceFileKind: String {
  case filler
  case update
  case folder
  case other

  var badgeLabel: String {
    switch self {
    case .filler: return "FILLER"
    case .update: return "OTA UPDATE"
    case .folder: return "FOLDER"
    case .other: return "FILE"
    }
  }
}

struct DeviceFileEntry: Identifiable, Equatable {
  let id: UInt32
  let filename: String
  let sizeBytes: UInt64
  let kind: DeviceFileKind
  var deleted: Bool = false

  var formattedSize: String {
    if kind == .folder && sizeBytes == 0 {
      return "Folder"
    }
    let mb = Double(sizeBytes) / 1_048_576.0
    if mb >= 1024.0 {
      return String(format: "%.2f GB", mb / 1024.0)
    } else if mb >= 1.0 {
      return String(format: "%.1f MB", mb)
    } else if sizeBytes >= 1024 {
      return String(format: "%.1f KB", Double(sizeBytes) / 1024.0)
    }
    return "\(sizeBytes) B"
  }
}

enum LogLevel {
  case info
  case success
  case warning
  case error
  case detail
}

struct LogEntry: Identifiable {
  let id = UUID()
  let timestamp: Date
  let level: LogLevel
  let message: String

  private static let formatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
  }()

  var formattedTime: String {
    Self.formatter.string(from: timestamp)
  }
}

enum USBTransportMode: Equatable {
  case mtp
  case usbMassStorage(mountPath: String?)

  var isUMS: Bool {
    if case .usbMassStorage = self { return true }
    return false
  }

  var mountPath: String? {
    if case .usbMassStorage(let path) = self { return path }
    return nil
  }

  var shortLabel: String {
    switch self {
    case .mtp: return "MTP"
    case .usbMassStorage: return "USB DRIVE"
    }
  }
}

struct DetectedUSBKindle: Equatable {
  let productName: String
  let vendorID: Int
  let productID: Int
  let locationID: UInt32
  let registryEntryID: UInt64
  let transport: USBTransportMode
  let firmwareVersion: String?

  init(
    productName: String,
    vendorID: Int,
    productID: Int,
    locationID: UInt32,
    registryEntryID: UInt64,
    transport: USBTransportMode = .mtp,
    firmwareVersion: String? = nil
  ) {
    self.productName = productName
    self.vendorID = vendorID
    self.productID = productID
    self.locationID = locationID
    self.registryEntryID = registryEntryID
    self.transport = transport
    self.firmwareVersion = firmwareVersion
  }

  /// Removes a device serial number from a USB product or model name. Some Kindles
  /// (e.g. the Colorsoft) report "Kindle Colorsoft <serial>" as their USB product
  /// name; the serial must not appear in the header, the log or screenshots.
  /// Strips the reported serial if known, and otherwise any word that looks like
  /// one (12+ characters of A-Z and 0-9 with at least 4 digits).
  static func removingSerial(from name: String, serial: String? = nil) -> String {
    var words = name.split(separator: " ").map(String.init)
    if let serial, !serial.isEmpty {
      words.removeAll { $0 == serial }
    }
    words.removeAll { word in
      word.count >= 12
        && word.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
        && word.filter(\.isNumber).count >= 4
    }
    let cleaned = words.joined(separator: " ")
    return cleaned.isEmpty ? "Kindle" : cleaned
  }

  /// Identifies the same physical model across replugs (the IORegistry entry ID
  /// changes on every reconnect, so it cannot be used here).
  var deviceKey: String {
    "\(vendorID):\(productID):\(productName):\(transport.isUMS)"
  }

  var displayName: String {
    if let fw = firmwareVersion, !fw.isEmpty {
      return fw
    }
    if transport.isUMS && productName == "Internal Storage" {
      return "Kindle (USB Mass Storage)"
    }
    return productName
  }
}

struct ErrorBanner: Equatable {
  let code: Int
  let title: String
  let message: String
  let hint: String
}

struct CompletionPopup: Identifiable, Equatable {
  let id = UUID()
  let title: String
  let message: String
}

enum DeviceConnectionState: Equatable {
  case disconnected
  case mounting(DetectedUSBKindle)
  case ready(DetectedUSBKindle)
  case replugRequired(modelName: String, sawUnplug: Bool, previousEntryID: UInt64)

  var isReady: Bool {
    if case .ready = self { return true }
    return false
  }

  var isReplugRequired: Bool {
    if case .replugRequired = self { return true }
    return false
  }

  var activeKindle: DetectedUSBKindle? {
    switch self {
    case .ready(let usb), .mounting(let usb):
      return usb
    case .disconnected, .replugRequired:
      return nil
    }
  }

  var isUMS: Bool {
    activeKindle?.transport.isUMS == true
  }
}

enum WorkerEvent: Equatable {
  case detecting(attempt: Int, maxAttempts: Int)
  case device(model: String)
  case storage(phase: String?, id: String, freeMB: Int, maxMB: Int)
  case scanResult(existingFillers: Int, maxFillerNum: Int, updateFiles: Int)
  case plan(targetMB: Int, chunkMB: Int, toWriteMB: Int)
  case chunkStart(index: Int, filename: String, sizeMB: Int)
  case chunkProgress(index: Int, pct: Int, sentBytes: UInt64, totalBytes: UInt64)
  case chunkDone(index: Int, filename: String, itemID: UInt32, sizeMB: Int, remainingMB: Int, copiedMB: Int)
  case fillDone(finalFreeMB: Int, targetMB: Int, copiedMB: Int, chunksWritten: Int)
  case fileFound(filename: String, itemID: UInt32, sizeBytes: UInt64, kind: DeviceFileKind)
  case fileDeleted(filename: String, itemID: UInt32, ok: Bool, sizeBytes: UInt64)
  case cleanDone(dryRun: Bool, matched: Int, deleted: Int, failed: Int, matchedMB: Int, freedMB: Int)
  case entry(filename: String, itemID: UInt32, sizeBytes: UInt64, kind: DeviceFileKind)
  case lsDone(count: Int, fillerCount: Int, fillerMB: Int, updateCount: Int)
  case cancelled
  case error(code: Int, message: String)
}

enum WorkerEventParser {
  static func parse(line: String) -> WorkerEvent? {
    guard line.hasPrefix("EVENT:") else { return nil }
    let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard let header = parts.first else { return nil }
    let eventName = String(header.dropFirst("EVENT:".count))

    var fields: [String: String] = [:]
    for token in parts.dropFirst() {
      if let eq = token.firstIndex(of: "=") {
        let key = String(token[..<eq])
        let val = String(token[token.index(after: eq)...])
        fields[key] = val
      }
    }

    switch eventName {
    case "DETECTING":
      return .detecting(
        attempt: Int(fields["attempt"] ?? "1") ?? 1,
        maxAttempts: Int(fields["max"] ?? "8") ?? 8
      )
    case "DEVICE":
      return .device(model: fields["model"] ?? "Kindle")
    case "STORAGE":
      return .storage(
        phase: fields["phase"],
        id: fields["id"] ?? "0x0",
        freeMB: Int(fields["free_mb"] ?? "0") ?? 0,
        maxMB: Int(fields["max_mb"] ?? "0") ?? 0
      )
    case "SCAN_RESULT":
      return .scanResult(
        existingFillers: Int(fields["existing_fillers"] ?? "0") ?? 0,
        maxFillerNum: Int(fields["max_filler_num"] ?? "0") ?? 0,
        updateFiles: Int(fields["update_files"] ?? "0") ?? 0
      )
    case "PLAN":
      return .plan(
        targetMB: Int(fields["target_mb"] ?? "80") ?? 80,
        chunkMB: Int(fields["chunk_mb"] ?? "512") ?? 512,
        toWriteMB: Int(fields["to_write_mb"] ?? "0") ?? 0
      )
    case "CHUNK_START":
      return .chunkStart(
        index: Int(fields["index"] ?? "0") ?? 0,
        filename: fields["filename"] ?? "",
        sizeMB: Int(fields["size_mb"] ?? "0") ?? 0
      )
    case "CHUNK_PROGRESS":
      return .chunkProgress(
        index: Int(fields["index"] ?? "0") ?? 0,
        pct: Int(fields["pct"] ?? "0") ?? 0,
        sentBytes: UInt64(fields["sent_bytes"] ?? "0") ?? 0,
        totalBytes: UInt64(fields["total_bytes"] ?? "0") ?? 0
      )
    case "CHUNK_DONE":
      return .chunkDone(
        index: Int(fields["index"] ?? "0") ?? 0,
        filename: fields["filename"] ?? "",
        itemID: UInt32(fields["item_id"] ?? "0") ?? 0,
        sizeMB: Int(fields["size_mb"] ?? "0") ?? 0,
        remainingMB: Int(fields["remaining_mb"] ?? "0") ?? 0,
        copiedMB: Int(fields["copied_mb"] ?? "0") ?? 0
      )
    case "DONE":
      return .fillDone(
        finalFreeMB: Int(fields["final_free_mb"] ?? "0") ?? 0,
        targetMB: Int(fields["target_mb"] ?? "80") ?? 80,
        copiedMB: Int(fields["copied_mb"] ?? "0") ?? 0,
        chunksWritten: Int(fields["chunks_written"] ?? "0") ?? 0
      )
    case "FILE_FOUND":
      return .fileFound(
        filename: fields["filename"] ?? "",
        itemID: UInt32(fields["item_id"] ?? "0") ?? 0,
        sizeBytes: UInt64(fields["size_bytes"] ?? "0") ?? 0,
        kind: DeviceFileKind(rawValue: fields["kind"] ?? "other") ?? .other
      )
    case "FILE_DELETED":
      return .fileDeleted(
        filename: fields["filename"] ?? "",
        itemID: UInt32(fields["item_id"] ?? "0") ?? 0,
        ok: (fields["ok"] ?? "0") == "1",
        sizeBytes: UInt64(fields["size_bytes"] ?? "0") ?? 0
      )
    case "CLEAN_DONE":
      return .cleanDone(
        dryRun: (fields["dry_run"] ?? "0") == "1",
        matched: Int(fields["matched"] ?? "0") ?? 0,
        deleted: Int(fields["deleted"] ?? "0") ?? 0,
        failed: Int(fields["failed"] ?? "0") ?? 0,
        matchedMB: Int(fields["matched_mb"] ?? "0") ?? 0,
        freedMB: Int(fields["freed_mb"] ?? "0") ?? 0
      )
    case "ENTRY":
      return .entry(
        filename: fields["filename"] ?? "",
        itemID: UInt32(fields["item_id"] ?? "0") ?? 0,
        sizeBytes: UInt64(fields["size_bytes"] ?? "0") ?? 0,
        kind: DeviceFileKind(rawValue: fields["kind"] ?? "other") ?? .other
      )
    case "LS_DONE":
      return .lsDone(
        count: Int(fields["count"] ?? "0") ?? 0,
        fillerCount: Int(fields["filler_count"] ?? "0") ?? 0,
        fillerMB: Int(fields["filler_mb"] ?? "0") ?? 0,
        updateCount: Int(fields["update_count"] ?? "0") ?? 0
      )
    case "CANCELLED":
      return .cancelled
    case "ERROR":
      return .error(
        code: Int(fields["code"] ?? "1") ?? 1,
        message: fields["message"] ?? "Unknown error"
      )
    default:
      return nil
    }
  }
}
