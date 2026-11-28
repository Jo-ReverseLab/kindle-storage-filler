// USBDeviceMonitor.swift - Passive IORegistry check for Amazon Kindle USB devices.
// Never opens a USB interface or MTP session (important for Colorsoft USB stability),
// and distinguishes MTP Kindles from USB Mass Storage (UMS) Kindles mounted under /Volumes/.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import Darwin
import Foundation
import IOKit
import IOKit.usb

enum PassiveUSBScanner {
  static let amazonVendorID = 0x1949
  private static let usbMassStorageInterfaceClass = 8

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
      let rawName =
        stringProperty(service, key: "USB Product Name")
        ?? stringProperty(service, key: kUSBProductString)
        ?? "Amazon Kindle"
      let serial =
        stringProperty(service, key: "USB Serial Number")
        ?? stringProperty(service, key: kUSBSerialNumberString)
      let name = DetectedUSBKindle.removingSerial(from: rawName, serial: serial)

      let (transport, firmware) = inspectTransport(for: service)

      return DetectedUSBKindle(
        productName: name,
        vendorID: vid,
        productID: pid,
        locationID: loc,
        registryEntryID: entryID,
        transport: transport,
        firmwareVersion: firmware
      )
    }
    return nil
  }

  /// Passively walks IOService children of the USB device to detect USB Mass Storage
  /// (bInterfaceClass == 8) and resolve its mounted /Volumes/ path via the IOMedia BSD Name.
  private static func inspectTransport(for usbService: io_registry_entry_t) -> (USBTransportMode, String?) {
    var isMassStorage = false
    var bsdNames: [String] = []

    var childIter: io_iterator_t = 0
    let kr = IORegistryEntryCreateIterator(
      usbService,
      kIOServicePlane,
      IOOptionBits(kIORegistryIterateRecursively),
      &childIter
    )
    if kr == KERN_SUCCESS {
      defer { IOObjectRelease(childIter) }
      while true {
        let child = IOIteratorNext(childIter)
        if child == 0 { break }
        defer { IOObjectRelease(child) }

        if let ifaceClass = intProperty(child, key: "bInterfaceClass"),
          ifaceClass == usbMassStorageInterfaceClass
        {
          isMassStorage = true
        }
        if let bsd = stringProperty(child, key: "BSD Name"), !bsd.isEmpty {
          bsdNames.append(bsd)
        }
      }
    }

    // Only a Mass Storage interface means UMS. A BSD Name alone can also belong to
    // other child nodes (e.g. a network interface) and must not switch the mode.
    if !isMassStorage {
      return (.mtp, nil)
    }

    let mountPath = resolveMountPath(forBSDNames: bsdNames)
    let firmware = mountPath.flatMap { readFirmwareVersion(atMountPath: $0) }
    return (.usbMassStorage(mountPath: mountPath), firmware)
  }

  private static func resolveMountPath(forBSDNames bsdNames: [String]) -> String? {
    guard !bsdNames.isEmpty else { return nil }

    let count = getfsstat(nil, 0, MNT_NOWAIT)
    guard count > 0 else { return nil }

    var mounts = Array(repeating: statfs(), count: Int(count))
    let bufSize = Int32(mounts.count * MemoryLayout<statfs>.stride)
    let actual = mounts.withUnsafeMutableBufferPointer { ptr in
      getfsstat(ptr.baseAddress, bufSize, MNT_NOWAIT)
    }
    guard actual > 0 else { return nil }

    for idx in 0..<Int(actual) {
      let fs = mounts[idx]
      let mntFrom = cString(from: fs.f_mntfromname)
      let mntOn = cString(from: fs.f_mntonname)
      guard mntOn.hasPrefix("/Volumes/") else { continue }

      let matchesBSD = bsdNames.contains { bsd in
        let devPath = "/dev/\(bsd)"
        return mntFrom == devPath || mntFrom.hasPrefix("\(devPath)s")
      }
      guard matchesBSD else { continue }

      if isValidKindleRoot(mntOn) {
        return mntOn
      }
    }
    return nil
  }

  /// The volume already belongs to an Amazon USB device (matched by BSD name), so
  /// this only checks the Kindle layout. Names are case-insensitive like FAT:
  /// Kindles report "system" or "System" depending on model and firmware.
  private static func isValidKindleRoot(_ mountPath: String) -> Bool {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    let docsPath = (mountPath as NSString).appendingPathComponent("documents")
    let sysPath = (mountPath as NSString).appendingPathComponent("system")
    return fm.fileExists(atPath: docsPath, isDirectory: &isDir) && isDir.boolValue
      && fm.fileExists(atPath: sysPath, isDirectory: &isDir) && isDir.boolValue
  }

  private static func readFirmwareVersion(atMountPath mountPath: String) -> String? {
    let versionPath = (mountPath as NSString).appendingPathComponent("system/version.txt")
    guard let raw = try? String(contentsOfFile: versionPath, encoding: .utf8) else {
      return nil
    }
    let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func cString<T>(from tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
      let bytes = raw.prefix { $0 != 0 }
      return String(decoding: bytes, as: UTF8.self)
    }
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
