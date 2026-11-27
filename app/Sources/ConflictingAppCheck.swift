// ConflictingAppCheck.swift - Detects running macOS apps known to claim MTP
// devices exclusively (OpenMTP, Android File Transfer, etc.).
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import AppKit
import Foundation

struct ConflictingApp: Identifiable, Equatable {
  let id: pid_t
  let name: String
  let bundleIdentifier: String
}

enum ConflictingAppChecker {
  private static let knownBundleIDs: Set<String> = [
    "io.ganeshrvel.openmtp",
    "com.google.android.mtpviewer",
    "com.google.android.mtpagent",
    "com.electronicteam.macdroid",
    "com.amazon.SendToKindle",
  ]

  private static let knownNameKeywords: [String] = [
    "openmtp",
    "android file transfer",
    "macdroid",
  ]

  static func runningConflicts() -> [ConflictingApp] {
    var result: [ConflictingApp] = []
    for app in NSWorkspace.shared.runningApplications {
      let bundleID = app.bundleIdentifier ?? ""
      let name = app.localizedName ?? bundleID
      let lowerName = name.lowercased()

      let matchesBundle = knownBundleIDs.contains(bundleID)
      let matchesName = knownNameKeywords.contains { lowerName.contains($0) }

      if matchesBundle || matchesName {
        result.append(ConflictingApp(id: app.processIdentifier, name: name, bundleIdentifier: bundleID))
      }
    }
    return result
  }

  @discardableResult
  static func terminate(_ app: ConflictingApp) -> Bool {
    guard let running = NSRunningApplication(processIdentifier: app.id) else {
      return false
    }
    return running.terminate()
  }
}
