// AppViewModel.swift - Central @MainActor state machine for KindleFill GUI.
// Coordinates passive USB detection (MTP and USB Mass Storage), automatic
// post-session replug tracking for MTP Kindles, conflicting-app checks, sleep
// inhibition, completion alerts, and helper process execution.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import AppKit
import Foundation

@MainActor
final class AppViewModel: ObservableObject {
  // MARK: - Passive Environment & Connection State
  @Published var connectionState: DeviceConnectionState = .disconnected
  @Published var conflictingApps: [ConflictingApp] = []

  // MARK: - User Settings
  @Published var selectedTab: AppTab = .fill
  @Published var targetFreeMB: Int = 80
  @Published var chunkSizeMB: Int = 512
  @Published var keepMacAwake: Bool = true
  @Published var showLogDrawer: Bool = true
  @Published var showDeleteConfirmation: Bool = false
  @Published var completionPopup: CompletionPopup?

  // MARK: - Active Session & Metrics
  @Published var isRunning: Bool = false
  @Published var activeAction: WorkerAction?
  @Published var statusHeadline: String = "Ready"
  @Published var statusDetail: String = "Plug in your Kindle over USB and choose an action."
  @Published var mtpModelName: String?
  @Published var storage: StorageSnapshot?

  // Fill progress
  @Published var plannedWriteMB: Int = 0
  @Published var copiedMB: Int = 0
  @Published var currentChunkName: String = ""
  @Published var currentChunkSizeMB: Int = 0
  @Published var currentChunkPct: Int = 0
  @Published var currentChunkSentBytes: UInt64 = 0
  @Published var chunksWritten: Int = 0
  @Published var transferSpeedMBps: Double = 0
  @Published var estimatedTimeRemaining: String = ""
  @Published var updateArtifactsDetected: Int = 0
  @Published var lastFillSummary: String?

  // Clean & Inspect state
  @Published var cleanEntries: [DeviceFileEntry] = []
  @Published var cleanSummary: String?
  @Published var inspectEntries: [DeviceFileEntry] = []
  @Published var inspectSummary: String?

  // Errors & Logs
  @Published var errorBanner: ErrorBanner?
  @Published var logs: [LogEntry] = []

  // MARK: - Private Infrastructure
  private let runner = MTPWorkerRunner()
  private let sleepInhibitor = SleepInhibitor()
  private let logFileURL: URL?
  private let fileLogFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    f.timeZone = .current
    return f
  }()
  private var pollTimer: Timer?
  private var lastActiveEntryID: UInt64 = 0
  private var lastActiveModelName: String = "Kindle"
  private var lastActiveTransport: USBTransportMode = .mtp
  private var sessionStartedAt: Date?
  private var lastReceivedError: Bool = false
  private var receivedCancelledEvent: Bool = false
  private var userRequestedCancel: Bool = false
  private var pollTickCount: Int = 0
  private var onRunFinished: (() -> Void)?
  /// Device the current `storage` snapshot belongs to, so a different Kindle
  /// never shows the previous device's numbers.
  private var storageOwnerKey: String?
  private var activeDeviceKey: String?

  /// Log file is rotated to kindlefill.log.1 once it grows beyond this size.
  private static let maxLogFileBytes: UInt64 = 1_000_000

  init() {
    if let libDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
      let logDir = libDir.appendingPathComponent("Logs/KindleFill", isDirectory: true)
      try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
      let url = logDir.appendingPathComponent("kindlefill.log")
      Self.rotateLogIfNeeded(url)
      self.logFileURL = url
    } else {
      self.logFileURL = nil
    }
    writeFileLogLine("=== KindleFill session started ===")
    refreshEnvironment()
    startPassiveMonitoring()
  }

  // MARK: - Computed Properties

  var canStartAction: Bool {
    !isRunning && connectionState.isReady
  }

  var activeTransport: USBTransportMode? {
    if isRunning {
      return lastActiveTransport
    }
    if let usb = connectionState.activeKindle {
      return usb.transport
    }
    if case .replugRequired = connectionState {
      return .mtp
    }
    return nil
  }

  var activeTransportIsUMS: Bool {
    activeTransport?.isUMS == true
  }

  var showConflictingAppsBanner: Bool {
    !conflictingApps.isEmpty && !activeTransportIsUMS
  }

  var headerTitle: String {
    if isRunning {
      return mtpModelName ?? lastActiveModelName
    }
    switch connectionState {
    case .disconnected:
      return "No Kindle Connected"
    case .mounting(let usb):
      return "\(usb.displayName) — Mounting…"
    case .ready(let usb):
      return "\(mtpModelName ?? usb.displayName) — Ready"
    case .replugRequired(_, let sawUnplug, _):
      return sawUnplug ? "Kindle Unplugged — Plug Back In" : "MTP Disconnected — Replug Kindle"
    }
  }

  var headerSubtitle: String {
    if isRunning {
      return statusDetail
    }
    switch connectionState {
    case .disconnected:
      return "Plug your Kindle in over USB (MTP or USB Mass Storage) and unlock the screen."
    case .mounting:
      return "Kindle USB Mass Storage detected — waiting for macOS to mount /Volumes/Kindle…"
    case .ready(let usb):
      if case .usbMassStorage(let path?) = usb.transport {
        return "USB Mass Storage mounted at \(path). Ready — no replug needed between actions."
      }
      return "Fresh MTP USB connection detected. Ready for one MTP session."
    case .replugRequired(_, let sawUnplug, _):
      if sawUnplug {
        return "USB disconnected. Plug the cable back in to automatically unlock the next action."
      }
      return "MTP drops after every action. Unplug and replug USB — KindleFill reconnects automatically."
    }
  }

  var overallFillProgress: Double {
    guard plannedWriteMB > 0 else { return 0 }
    let currentMB = Double(currentChunkSentBytes) / 1_048_576.0
    let doneMB = Double(copiedMB) + currentMB
    return min(1.0, max(0.0, doneMB / Double(plannedWriteMB)))
  }

  var liveEstimatedFreeMB: Int? {
    guard let storage else { return nil }
    if case .fill = activeAction, isRunning {
      let currentMB = Int(currentChunkSentBytes / 1_048_576)
      return max(0, storage.freeMB - copiedMB - currentMB)
    }
    return storage.freeMB
  }

  // MARK: - Passive Automatic USB & Conflicting App Monitoring

  private func startPassiveMonitoring() {
    pollTimer?.invalidate()
    pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      Task { @MainActor in
        self?.refreshEnvironment()
      }
    }
  }

  func refreshEnvironment() {
    pollTickCount += 1

    // Check conflicting apps every 2 seconds (every 4th 0.5s tick)
    if pollTickCount == 1 || pollTickCount % 4 == 0 {
      conflictingApps = ConflictingAppChecker.runningConflicts()
    }

    // Never change connection state mid-transfer; passive IORegistry reads never open MTP.
    guard !isRunning else { return }

    let found = PassiveUSBScanner.findConnectedKindle()

    if let found, let owner = storageOwnerKey, owner != found.deviceKey {
      storage = nil
      storageOwnerKey = nil
    }

    switch connectionState {
    case .disconnected:
      if let found {
        applyDetectedKindle(found, reconnected: false)
      }

    case .mounting(let previous):
      if let found {
        if case .usbMassStorage(let path?) = found.transport {
          connectionState = .ready(found)
          lastActiveEntryID = found.registryEntryID
          lastActiveModelName = found.displayName
          lastActiveTransport = found.transport
          errorBanner = nil
          appendLog(.success, "Kindle volume mounted at \(path) (\(found.displayName)) — ready.")
        } else if !found.transport.isUMS {
          applyDetectedKindle(found, reconnected: false)
        } else if found.registryEntryID != previous.registryEntryID {
          connectionState = .mounting(found)
        }
      } else {
        connectionState = .disconnected
        mtpModelName = nil
        appendLog(.detail, "Kindle disconnected from USB.")
      }

    case .ready(let previous):
      if let found {
        if case .usbMassStorage(nil) = found.transport {
          connectionState = .mounting(found)
          appendLog(.detail, "Kindle volume unmounted — waiting for remount...")
        } else if found.registryEntryID != previous.registryEntryID || found.transport != previous.transport {
          connectionState = .ready(found)
          lastActiveEntryID = found.registryEntryID
          lastActiveModelName = found.displayName
          lastActiveTransport = found.transport
          appendLog(.info, "Updated USB connection: \(usbDescription(found)).")
        }
      } else {
        connectionState = .disconnected
        mtpModelName = nil
        appendLog(.detail, "Kindle disconnected from USB.")
      }

    case .replugRequired(let modelName, let sawUnplug, let previousEntryID):
      if let found {
        if found.transport.isUMS {
          applyDetectedKindle(found, reconnected: true)
        } else if sawUnplug || found.registryEntryID != previousEntryID {
          connectionState = .ready(found)
          lastActiveEntryID = found.registryEntryID
          lastActiveModelName = found.displayName
          lastActiveTransport = found.transport
          errorBanner = nil
          appendLog(.success, "Kindle reconnected (\(found.displayName)) — ready for next MTP session.")
        }
      } else if !sawUnplug {
        connectionState = .replugRequired(
          modelName: modelName,
          sawUnplug: true,
          previousEntryID: previousEntryID
        )
        appendLog(.detail, "Kindle unplugged — waiting for USB reconnect...")
      }
    }
  }

  private func applyDetectedKindle(_ found: DetectedUSBKindle, reconnected: Bool) {
    lastActiveEntryID = found.registryEntryID
    lastActiveModelName = found.displayName
    lastActiveTransport = found.transport
    errorBanner = nil
    switch found.transport {
    case .mtp:
      connectionState = .ready(found)
      appendLog(
        reconnected ? .success : .info,
        "Kindle detected on USB: \(usbDescription(found)) (ready for one MTP session)."
      )
    case .usbMassStorage(let path?):
      connectionState = .ready(found)
      appendLog(
        reconnected ? .success : .info,
        "Kindle detected on USB Mass Storage at \(path): \(found.displayName) (ready)."
      )
    case .usbMassStorage(nil):
      connectionState = .mounting(found)
      appendLog(.info, "Kindle USB Mass Storage detected (\(found.productName)) — waiting for macOS mount...")
    }
  }

  private func usbDescription(_ usb: DetectedUSBKindle) -> String {
    switch usb.transport {
    case .mtp:
      return "\(usb.displayName) [MTP, PID 0x\(String(format: "%04X", usb.productID))]"
    case .usbMassStorage(let path?):
      return "\(usb.displayName) [USB Mass Storage: \(path), PID 0x\(String(format: "%04X", usb.productID))]"
    case .usbMassStorage(nil):
      return "\(usb.displayName) [USB Mass Storage (mounting), PID 0x\(String(format: "%04X", usb.productID))]"
    }
  }

  func allowRetryWithoutReplug() {
    guard !isRunning else { return }
    if let found = PassiveUSBScanner.findConnectedKindle() {
      if case .usbMassStorage(nil) = found.transport {
        connectionState = .mounting(found)
      } else {
        connectionState = .ready(found)
      }
      lastActiveEntryID = found.registryEntryID
      lastActiveModelName = found.displayName
      lastActiveTransport = found.transport
      appendLog(.warning, "Manual override enabled: trying next session without replugging USB.")
    } else {
      connectionState = .disconnected
    }
  }

  func quitConflictingApp(_ app: ConflictingApp) {
    if ConflictingAppChecker.terminate(app) {
      appendLog(.info, "Sent quit request to \(app.name).")
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
        self?.conflictingApps = ConflictingAppChecker.runningConflicts()
      }
    } else {
      appendLog(.warning, "Could not quit \(app.name) automatically. Please close it manually.")
    }
  }

  // MARK: - Actions

  /// Tells the helper exactly which transport to use. In MTP mode `--mtp` stops
  /// the helper from ever falling back to a mounted volume.
  private func activeTransportArguments() -> [String] {
    if case .ready(let usb) = connectionState {
      if let mountPath = usb.transport.mountPath {
        return ["--mount", mountPath]
      }
      if !usb.transport.isUMS {
        return ["--mtp"]
      }
    }
    return []
  }

  func startFill() {
    guard canStartAction else { return }
    let mountArgs = activeTransportArguments()
    resetRunState(for: .fill(targetMB: targetFreeMB, chunkMB: chunkSizeMB))
    lastFillSummary = nil

    var args = [
      "--target-mb", "\(targetFreeMB)",
      "--chunk-mb", "\(chunkSizeMB)",
      "--machine-output",
    ]
    args.append(contentsOf: mountArgs)
    let modeText = lastActiveTransport.isUMS ? "USB Mass Storage" : "single-session MTP"
    appendLog(.info, "Starting \(modeText) fill (target: ~\(targetFreeMB) MB free, chunk: \(chunkSizeMB) MB).")
    launchWorker(tool: .fill, arguments: args)
  }

  func startClean(dryRun: Bool) {
    guard canStartAction else { return }
    let mountArgs = activeTransportArguments()
    resetRunState(for: .clean(dryRun: dryRun))
    cleanEntries.removeAll()
    cleanSummary = nil

    var args = ["--machine-output"]
    if dryRun {
      args.append("--dry-run")
    }
    args.append(contentsOf: mountArgs)
    appendLog(
      .info,
      dryRun
        ? "Starting cleanup preview (dry run)..."
        : "Starting cleanup of filler files and downloaded update packages...")
    launchWorker(tool: .clean, arguments: args)
  }

  func startInspect() {
    guard canStartAction else { return }
    let mountArgs = activeTransportArguments()
    resetRunState(for: .inspect)
    inspectEntries.removeAll()
    inspectSummary = nil

    var args = ["--machine-output"]
    args.append(contentsOf: mountArgs)
    let modeText = lastActiveTransport.isUMS ? "USB Mass Storage" : "one MTP session"
    appendLog(.info, "Inspecting Kindle root directory via \(modeText)...")
    launchWorker(tool: .list, arguments: args)
  }

  func cancelCurrentOperation() {
    guard isRunning else { return }
    userRequestedCancel = true
    statusHeadline = "Cancelling..."
    if case .fill = activeAction {
      statusDetail = "Stopping the transfer and removing the unfinished file..."
    } else {
      statusDetail = "Stopping..."
    }
    appendLog(.warning, "Cancel requested by user.")
    runner.cancel()
  }

  /// Stops a running helper before the app quits and calls `completion` once it
  /// has exited, so it never dies mid-file when the GUI disappears.
  func stopForQuit(completion: @escaping () -> Void) {
    guard isRunning else {
      completion()
      return
    }
    onRunFinished = completion
    cancelCurrentOperation()
  }

  func handleAppWillTerminate() {
    pollTimer?.invalidate()
    sleepInhibitor.stop()
    writeFileLogLine("=== KindleFill session ended ===")
  }

  func clearLogs() {
    logs.removeAll()
  }

  func copyLogsToPasteboard() {
    let text = logs.map { "[\($0.formattedTime)] \($0.message)" }.joined(separator: "\n")
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    appendLog(.detail, "Log copied to clipboard.")
  }

  func revealLogFileInFinder() {
    guard let logFileURL else { return }
    NSWorkspace.shared.activateFileViewerSelecting([logFileURL])
  }

  // MARK: - Worker Execution

  private func resetRunState(for action: WorkerAction) {
    if case .ready(let usb) = connectionState {
      activeDeviceKey = usb.deviceKey
      lastActiveEntryID = usb.registryEntryID
      lastActiveModelName = usb.displayName
      lastActiveTransport = usb.transport
    }
    isRunning = true
    activeAction = action
    errorBanner = nil
    completionPopup = nil
    lastReceivedError = false
    receivedCancelledEvent = false
    userRequestedCancel = false
    plannedWriteMB = 0
    copiedMB = 0
    currentChunkName = ""
    currentChunkSizeMB = 0
    currentChunkPct = 0
    currentChunkSentBytes = 0
    chunksWritten = 0
    transferSpeedMBps = 0
    estimatedTimeRemaining = ""
    updateArtifactsDetected = 0
    sessionStartedAt = Date()
    statusHeadline = action.displayTitle
    statusDetail =
      lastActiveTransport.isUMS
      ? "Opening mounted Kindle volume..."
      : "Looking for Kindle over MTP..."

    if keepMacAwake {
      sleepInhibitor.start(reason: "KindleFill: \(action.displayTitle)")
    }
  }

  private func launchWorker(tool: MTPWorkerRunner.HelperTool, arguments: [String]) {
    // DispatchQueue.main.async keeps the helper's order (separate Tasks would not).
    let started = runner.start(
      tool: tool,
      arguments: arguments,
      onEvent: { [weak self] event in
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self?.handleEvent(event) }
        }
      },
      onStderrLine: { [weak self] line in
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self?.handleStderr(line) }
        }
      },
      onExit: { [weak self] status in
        DispatchQueue.main.async {
          MainActor.assumeIsolated { self?.handleExit(status) }
        }
      }
    )

    if !started {
      isRunning = false
      activeAction = nil
      sleepInhibitor.stop()
      let msg = "Bundled helper '\(tool.rawValue)' was not found. Rebuild the app with 'make app'."
      errorBanner = ErrorBanner(
        code: -1,
        title: "Missing Helper Binary",
        message: msg,
        hint: "Run 'make app' in the project root (requires 'brew install libmtp')."
      )
      appendLog(.error, msg)
      statusHeadline = "Helper Missing"
      statusDetail = msg
    }
  }

  // MARK: - Event Handling

  private func handleEvent(_ event: WorkerEvent) {
    switch event {
    case .detecting(let attempt, let maxAttempts):
      statusDetail = "Looking for the Kindle (attempt \(attempt)/\(maxAttempts))..."

    case .device(let reportedModel):
      let model = DetectedUSBKindle.removingSerial(from: reportedModel)
      mtpModelName = model
      lastActiveModelName = model
      appendLog(.info, "Connected device: \(model)")

    case .storage(let phase, let id, let freeMB, let maxMB):
      storage = StorageSnapshot(id: id, freeMB: freeMB, maxMB: maxMB)
      storageOwnerKey = activeDeviceKey
      if let phase {
        appendLog(
          .info,
          "Storage (\(phase)): \(StorageSnapshot.formatMB(freeMB)) free / \(StorageSnapshot.formatMB(maxMB)) total")
      } else {
        appendLog(.info, "Storage: \(StorageSnapshot.formatMB(freeMB)) free / \(StorageSnapshot.formatMB(maxMB)) total")
      }

    case .scanResult(let existingFillers, let maxFillerNum, let updateFiles):
      updateArtifactsDetected = updateFiles
      if existingFillers > 0 {
        appendLog(
          .info,
          "Found \(existingFillers) existing FILLER file(s); continuing after FILLER_\(String(format: "%03d", maxFillerNum)).dat."
        )
      }
      if updateFiles > 0 {
        appendLog(
          .warning,
          "Detected \(updateFiles) leftover update*.bin/.partial file(s) in Kindle root! Delete them with Clean Up before going online."
        )
      }

    case .plan(let targetMB, let chunkMB, let toWriteMB):
      plannedWriteMB = max(0, toWriteMB)
      sessionStartedAt = Date()
      if toWriteMB > 0 {
        statusDetail =
          "Planned transfer: ~\(StorageSnapshot.formatMB(toWriteMB)) in \(chunkMB) MB chunks (target ~\(targetMB) MB free)."
        appendLog(.info, statusDetail)
      }

    case .chunkStart(_, let filename, let sizeMB):
      currentChunkName = filename
      currentChunkSizeMB = sizeMB
      currentChunkPct = 0
      currentChunkSentBytes = 0
      statusHeadline = "Transferring \(filename)"
      statusDetail = "\(sizeMB) MB chunk — \(copiedMB) / \(plannedWriteMB) MB completed"
      appendLog(.detail, "Sending \(filename) (\(sizeMB) MB)...")

    case .chunkProgress(_, let pct, let sentBytes, _):
      currentChunkPct = pct
      currentChunkSentBytes = sentBytes
      updateSpeedAndETA()

    case .chunkDone(_, let filename, let itemID, let sizeMB, let remainingMB, let totalCopiedMB):
      copiedMB = totalCopiedMB
      chunksWritten += 1
      currentChunkSentBytes = 0
      currentChunkPct = 100
      updateSpeedAndETA()
      appendLog(.success, "Transferred \(filename) (\(sizeMB) MB, ID \(itemID)) — \(max(0, remainingMB)) MB remaining.")

    case .fillDone(let finalFreeMB, let targetMB, let totalCopiedMB, let totalChunks):
      copiedMB = totalCopiedMB
      chunksWritten = totalChunks
      if var snap = storage {
        snap.freeMB = max(0, finalFreeMB)
        storage = snap
      }
      let summary =
        totalChunks == 0
        ? "Storage is already full enough (\(finalFreeMB) MB free, target ~\(targetMB) MB)."
        : "Finished! ~\(finalFreeMB) MB free remaining (\(totalCopiedMB) MB written in \(totalChunks) file(s)). Keep FILLER_*.dat files on the Kindle until your jailbreak is complete."
      lastFillSummary = summary
      statusHeadline = "Fill Complete"
      statusDetail = summary
      appendLog(.success, summary)
      let nextStepNote =
        lastActiveTransport.isUMS
        ? "Remember to eject the Kindle volume in Finder before unplugging USB."
        : "MTP Kindles disconnect after each action. Unplug and replug the USB cable before running another action."
      presentCompletionPopup(
        title: "Kindle Storage Fill Complete",
        message: "\(summary)\n\n\(nextStepNote)"
      )

    case .fileFound(let filename, let itemID, let sizeBytes, let kind):
      cleanEntries.append(DeviceFileEntry(id: itemID, filename: filename, sizeBytes: sizeBytes, kind: kind))

    case .fileDeleted(let filename, let itemID, let ok, _):
      if let idx = cleanEntries.firstIndex(where: { $0.id == itemID }) {
        cleanEntries[idx].deleted = ok
      }
      appendLog(
        ok ? .success : .error,
        ok ? "Deleted \(filename) (ID \(itemID))." : "Failed to delete \(filename) (ID \(itemID)).")

    case .cleanDone(let dryRun, let matched, let deleted, let failed, let matchedMB, let freedMB):
      let summary: String
      if dryRun {
        summary =
          matched == 0
          ? "Preview complete: no filler files or downloaded update packages found."
          : "Preview complete: found \(matched) file(s) totalling \(StorageSnapshot.formatMB(matchedMB))."
      } else {
        summary =
          matched == 0
          ? "Nothing to delete — Kindle root is already clean."
          : "Deleted \(deleted) of \(matched) file(s), freed \(StorageSnapshot.formatMB(freedMB)) (\(failed) failed)."
      }
      cleanSummary = summary
      statusHeadline = dryRun ? "Preview Complete" : "Cleanup Complete"
      statusDetail = summary
      appendLog(failed == 0 ? .success : .warning, summary)
      let cleanNextNote =
        lastActiveTransport.isUMS
        ? "USB Mass Storage stays connected — you can run the next action immediately or eject in Finder."
        : "Unplug and replug the USB cable before starting the next action."
      presentCompletionPopup(
        title: dryRun ? "Cleanup Preview Complete" : "Cleanup Complete",
        message: "\(summary)\n\n\(cleanNextNote)"
      )

    case .entry(let filename, let itemID, let sizeBytes, let kind):
      inspectEntries.append(DeviceFileEntry(id: itemID, filename: filename, sizeBytes: sizeBytes, kind: kind))

    case .lsDone(let count, let fillerCount, let fillerMB, let updateCount):
      updateArtifactsDetected = updateCount
      let summary =
        "\(count) root item(s): \(fillerCount) filler file(s) (\(StorageSnapshot.formatMB(fillerMB))), \(updateCount) update artifact(s)."
      inspectSummary = summary
      statusHeadline = "Inspection Complete"
      statusDetail = summary
      appendLog(.success, summary)
      let lsNextNote =
        lastActiveTransport.isUMS
        ? "USB Mass Storage stays connected — no replug needed before running Fill or Clean Up."
        : "Unplug and replug the USB cable before starting the next action."
      presentCompletionPopup(
        title: "Device Inspection Complete",
        message: "\(summary)\n\n\(lsNextNote)"
      )

    case .cancelled:
      receivedCancelledEvent = true
      presentCancelled()

    case .error(let code, let message):
      lastReceivedError = true
      errorBanner = makeErrorBanner(code: code, message: message)
      statusHeadline = errorBanner?.title ?? "Error"
      statusDetail = message
      appendLog(.error, "Error (\(code)): \(message)")
    }
  }

  private func presentCompletionPopup(title: String, message: String) {
    completionPopup = CompletionPopup(title: title, message: message)
    NSApp.requestUserAttention(.informationalRequest)
  }

  private func handleStderr(_ line: String) {
    if line.hasPrefix("Error (") { return }
    if !line.isEmpty {
      appendLog(.detail, line)
    }
  }

  private func handleExit(_ status: Int32) {
    isRunning = false
    sleepInhibitor.stop()

    let currentUSB = PassiveUSBScanner.findConnectedKindle()
    if lastActiveTransport.isUMS {
      // USB Mass Storage stays mounted across actions — no replug required.
      if let currentUSB {
        if case .usbMassStorage(nil) = currentUSB.transport {
          connectionState = .mounting(currentUSB)
        } else {
          connectionState = .ready(currentUSB)
        }
      } else {
        connectionState = .disconnected
        mtpModelName = nil
      }
    } else if status == 1 && currentUSB == nil {
      connectionState = .disconnected
    } else if status != 2 {
      // Automatically mark MTP devices as replug-required after ANY session (or failed
      // MTP attempt), because Colorsoft / modern MTP Kindles drop their MTP endpoint.
      let entryID = currentUSB?.registryEntryID ?? lastActiveEntryID
      connectionState = .replugRequired(
        modelName: mtpModelName ?? lastActiveModelName,
        sawUnplug: (currentUSB == nil),
        previousEntryID: entryID
      )
      appendLog(
        .info, "MTP session closed. Unplug and replug the Kindle USB cable to automatically unlock the next action.")
    }

    if userRequestedCancel && status != 0 && !lastReceivedError {
      // Stopped by the user. If the helper had to be killed it could not report
      // CANCELLED itself, so show the cancel result here instead of an error.
      if !receivedCancelledEvent {
        appendLog(.warning, "Helper stopped (exit status \(status)).")
        presentCancelled()
      }
    } else if status != 0 && status != 130 && !lastReceivedError {
      errorBanner = makeErrorBanner(
        code: Int(status),
        message: "Helper exited unexpectedly with status \(status)."
      )
      statusHeadline = "Operation Failed"
      statusDetail = "Exit code \(status). Check the activity log for details."
      appendLog(.error, "Helper process exited with code \(status).")
    }
    activeAction = nil

    if let finished = onRunFinished {
      onRunFinished = nil
      finished()
    }
  }

  private func presentCancelled() {
    let what: String
    let nextStep: String
    switch activeAction {
    case .fill:
      what =
        "The fill was stopped. Complete FILLER files stay on the Kindle; the unfinished file was removed."
      nextStep =
        lastActiveTransport.isUMS
        ? "You can resume immediately — numbering continues automatically."
        : "Unplug and replug the USB cable before resuming — numbering continues automatically."
    case .clean(let dryRun):
      what =
        dryRun
        ? "The preview was stopped. Nothing was changed on the Kindle."
        : "Cleanup was stopped. Files already deleted stay deleted; nothing else was changed."
      nextStep =
        lastActiveTransport.isUMS
        ? "You can run Clean Up again at any time."
        : "Unplug and replug the USB cable before the next action."
    case .inspect, .none:
      what = "The inspection was stopped. Nothing was changed on the Kindle."
      nextStep =
        lastActiveTransport.isUMS
        ? "You can start the next action immediately."
        : "Unplug and replug the USB cable before the next action."
    }
    statusHeadline = "Cancelled"
    statusDetail = what
    appendLog(.warning, what)
    presentCompletionPopup(title: "Operation Cancelled", message: "\(what)\n\n\(nextStep)")
  }

  private func updateSpeedAndETA() {
    guard let started = sessionStartedAt else { return }
    let elapsed = Date().timeIntervalSince(started)
    guard elapsed > 1.0 else { return }

    let transferredMB = Double(copiedMB) + (Double(currentChunkSentBytes) / 1_048_576.0)
    guard transferredMB > 0.5 else { return }

    let speed = transferredMB / elapsed
    transferSpeedMBps = speed

    let remainingMB = max(0.0, Double(plannedWriteMB) - transferredMB)
    if speed > 0.1 {
      let secs = Int(remainingMB / speed)
      if secs >= 60 {
        estimatedTimeRemaining = "\(secs / 60)m \(secs % 60)s remaining"
      } else {
        estimatedTimeRemaining = "\(secs)s remaining"
      }
    }
  }

  private func makeErrorBanner(code: Int, message: String) -> ErrorBanner {
    switch code {
    case 1:
      return ErrorBanner(
        code: code,
        title: "No Kindle Device Found",
        message: message,
        hint:
          "Unlock the Kindle and check that it shows its USB screen. Then unplug and replug the cable and wait for the green Ready badge."
      )
    case 2:
      return ErrorBanner(
        code: code,
        title: "USB Device Busy",
        message: message,
        hint: "Quit OpenMTP, Android File Transfer, MacDroid, or Image Capture, then replug the Kindle and retry."
      )
    case 3:
      return ErrorBanner(
        code: code,
        title: "Storage Unavailable",
        message: message,
        hint: "Unlock the Kindle and check that it shows its USB screen, then retry."
      )
    case 5:
      if case .fill = activeAction {
        return ErrorBanner(
          code: code,
          title: "Transfer Interrupted",
          message: message,
          hint:
            lastActiveTransport.isUMS
            ? "Make sure the Kindle volume is still mounted, then click Fill Kindle Storage again — numbering resumes automatically."
            : "Unplug and replug the Kindle — once Ready turns green, click Fill Kindle Storage again to resume automatically."
        )
      }
      let title: String
      if case .clean = activeAction {
        title = "Cleanup Incomplete"
      } else {
        title = "Operation Incomplete"
      }
      return ErrorBanner(
        code: code,
        title: title,
        message: message,
        hint:
          lastActiveTransport.isUMS
          ? "Make sure the Kindle volume is still mounted, then run the action again."
          : "Unplug and replug the Kindle — once Ready turns green, run the action again."
      )
    default:
      return ErrorBanner(
        code: code,
        title: "Operation Error (Code \(code))",
        message: message,
        hint: "Inspect the Activity Log below for technical details."
      )
    }
  }

  private func appendLog(_ level: LogLevel, _ message: String) {
    let entry = LogEntry(timestamp: Date(), level: level, message: message)
    logs.append(entry)
    if logs.count > 400 {
      logs.removeFirst(logs.count - 400)
    }
    let tag: String
    switch level {
    case .info: tag = "INFO"
    case .success: tag = "OK"
    case .warning: tag = "WARN"
    case .error: tag = "ERROR"
    case .detail: tag = "DETAIL"
    }
    writeFileLogLine("[\(fileLogFormatter.string(from: entry.timestamp))] [\(tag)] \(message)")
  }

  private static func rotateLogIfNeeded(_ url: URL) {
    let fm = FileManager.default
    guard let attrs = try? fm.attributesOfItem(atPath: url.path),
      let size = attrs[.size] as? UInt64, size > maxLogFileBytes
    else { return }
    let previous = url.appendingPathExtension("1")
    try? fm.removeItem(at: previous)
    try? fm.moveItem(at: url, to: previous)
  }

  private func writeFileLogLine(_ line: String) {
    guard let logFileURL, let data = "\(line)\n".data(using: .utf8) else { return }
    let fm = FileManager.default
    if !fm.fileExists(atPath: logFileURL.path) {
      fm.createFile(atPath: logFileURL.path, contents: data)
      return
    }
    if let handle = try? FileHandle(forWritingTo: logFileURL) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: data)
    }
  }
}
