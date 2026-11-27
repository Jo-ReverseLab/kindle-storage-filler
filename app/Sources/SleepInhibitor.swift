// SleepInhibitor.swift - Prevents macOS idle sleep during long MTP transfers
// (native IOKit equivalent of `caffeinate -is`).
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import Foundation
import IOKit.pwr_mgt

final class SleepInhibitor {
  private var assertionID: IOPMAssertionID = 0
  private var isActive = false

  func start(reason: String = "KindleFill MTP storage transfer") {
    guard !isActive else { return }
    let result = IOPMAssertionCreateWithName(
      kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
      IOPMAssertionLevel(kIOPMAssertionLevelOn),
      reason as CFString,
      &assertionID
    )
    if result == kIOReturnSuccess {
      isActive = true
    }
  }

  func stop() {
    guard isActive else { return }
    IOPMAssertionRelease(assertionID)
    assertionID = 0
    isActive = false
  }

  deinit {
    stop()
  }
}
