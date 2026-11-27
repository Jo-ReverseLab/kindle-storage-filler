// USBDeviceMonitor.swift - Passive IORegistry check for Amazon Kindle USB devices.
// Never opens a USB interface or MTP session (important for Colorsoft USB stability).
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import Foundation
import IOKit
import IOKit.usb

enum PassiveUSBScanner {
  static let amazonVendorID = 0x1949

  static func findConnectedKindle() -> DetectedUSBKindle? {
    let classes = ["IOUSBHostDevice", kIOUSBDeviceClassName]
    for className in classes {
      if let found = scan(matchingClass: className) {
        return found
      }
    }
    return nil
  }

  private static func scan(matchingClass: String) -> DetectedUSBKindle? {
    guard let matching = IOServiceMatching(matchingClass) else { return nil }
    var iterator: io_iterator_t = 0
    let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
    guard kr == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iterator) }

    while true {
      let service = IOIteratorNext(iterator)
      if service == 0 { break }
      defer { IOObjectRelease(service) }

      guard let vid = intProperty(service, key: kUSBVendorID), vid == amazonVendorID else {
        continue
      }

      let pid = intProperty(service, key: kUSBProductID) ?? 0
      let loc = UInt32(intProperty(service, key: "locationID") ?? 0)
      var entryID: UInt64 = 0
      IORegistryEntryGetRegistryEntryID(service, &entryID)
      let name =
        stringProperty(service, key: "USB Product Name")
        ?? stringProperty(service, key: kUSBProductString)
        ?? "Amazon Kindle"
      return DetectedUSBKindle(
        productName: name,
        vendorID: vid,
        productID: pid,
        locationID: loc,
        registryEntryID: entryID
      )
    }
    return nil
  }

  private static func intProperty(_ service: io_registry_entry_t, key: String) -> Int? {
    guard
      let cfVal = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    else {
      return nil
    }
    return (cfVal as? NSNumber)?.intValue
  }

  private static func stringProperty(_ service: io_registry_entry_t, key: String) -> String? {
    guard
      let cfVal = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    else {
      return nil
    }
    return cfVal as? String
  }
}
