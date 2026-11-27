// AppViewModel.swift - Central @MainActor state machine for KindleFill GUI.
// Coordinates passive USB detection, conflicting-app checks, sleep inhibition,
// and single-session MTP helper execution.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import AppKit
import Foundation

@MainActor
final class AppViewModel: ObservableObject {
  // MARK: - Passive Environment State
  @Published var detectedKindle: DetectedUSBKindle?
  @Published var conflictingApps: [ConflictingApp] = []
  @Published var needsReplugHint: Bool = false

  // MARK: - User Settings
  @Published var selectedTab: AppTab = .fill
  @Published var targetFreeMB: Int = 80
  @Published var chunkSizeMB: Int = 512
  @Published var keepMacAwake: Bool = true
  @Published var showLogDrawer: Bool = true
  @Published var showDeleteConfirmation: Bool = false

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
  private var pollTimer: Timer?
  private var lastKnownLocationID: UInt32?
  private var sessionStartedAt: Date?
  private var lastReceivedError: Bool = false

  init() {
    refreshEnvironment()
    startPassiveMonitoring()
  }

  // MARK: - Computed Properties

  var deviceDisplayName: String {
    if let mtpModelName, !mtpModelName.isEmpty {
      return mtpModelName
    }
    if let detectedKindle {
      return detectedKindle.productName
    }
    return "No Kindle detected on USB"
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

  // MARK: - Passive USB & Conflicting App Monitoring

  private func startPassiveMonitoring() {
    pollTimer?.invalidate()
    pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
      Task { @MainActor in
        self?.refreshEnvironment()
      }
    }
  }

  func refreshEnvironment() {
    conflictingApps = ConflictingAppChecker.runningConflicts()

    // Passive IORegistry scan never opens an MTP session.
    let found = PassiveUSBScanner.findConnectedKindle()
    let prevFound = detectedKindle

    if let found {
      if prevFound == nil || (lastKnownLocationID != nil && lastKnownLocationID != found.locationID) {
        // Fresh plug-in detected! Clear any "replug required" hint.
        needsReplugHint = false
        appendLog(.info, "USB Kindle detected: \(found.productName) (VID 0x1949, PID 0x\(String(format: "%04x", found.productID))).")
      }
      lastKnownLocationID = found.locationID
    } else if prevFound != nil {
      needsReplugHint = false
      appendLog(.detail, "Kindle disconnected from USB.")
    }
    detectedKindle = found
  }

  func quitConflictingApp(_ app: ConflictingApp) {
    if ConflictingAppChecker.terminate(app) {
      appendLog(.info, "Sent quit request to \(app.name).")
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
        self?.refreshEnvironment()
      }
    } else {
      appendLog(.warning, "Could not quit \(app.name) automatically. Please close it manually.")
    }
  }

  // MARK: - Actions

  func startFill() {
    guard !isRunning else { return }
    resetRunState(for: .fill(targetMB: targetFreeMB, chunkMB: chunkSizeMB))
    lastFillSummary = nil

    let args = [
      "--target-mb", "\(targetFreeMB)",
      "--chunk-mb", "\(chunkSizeMB)",
      "--machine-output"
    ]
    appendLog(.info, "Starting single-session fill (target: ~\(targetFreeMB) MB free, chunk: \(chunkSizeMB) MB).")
    launchWorker(tool: .fill, arguments: args)
  }

  func startClean(dryRun: Bool) {
    guard !isRunning else { return }
    resetRunState(for: .clean(dryRun: dryRun))
    cleanEntries.removeAll()
    cleanSummary = nil

    var args = ["--machine-output"]
    if dryRun {
      args.append("--dry-run")
    }
    appendLog(.info, dryRun ? "Starting cleanup preview (dry run)..." : "Starting cleanup of FILLER_* and update*.bin files...")
    launchWorker(tool: .clean, arguments: args)
  }

  func startInspect() {
    guard !isRunning else { return }
    resetRunState(for: .inspect)
    inspectEntries.removeAll()
    inspectSummary = nil

    appendLog(.info, "Inspecting Kindle root directory in one MTP session...")
    launchWorker(tool: .list, arguments: ["--machine-output"])
  }

  func cancelCurrentOperation() {
    guard isRunning else { return }
    statusHeadline = "Cancelling..."
    statusDetail = "Stopping transfer and removing temporary file..."
    appendLog(.warning, "Cancel requested by user.")
    runner.cancel()
  }

  func handleAppWillTerminate() {
    pollTimer?.invalidate()
    if isRunning {
      runner.cancel()
    }
    sleepInhibitor.stop()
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

  // MARK: - Worker Execution

  private func resetRunState(for action: WorkerAction) {
    isRunning = true
    activeAction = action
    errorBanner = nil
    lastReceivedError = false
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
    statusDetail = "Looking for Kindle over MTP..."

    if keepMacAwake {
      sleepInhibitor.start(reason: "KindleFill: \(action.displayTitle)")
    }
  }

  private func launchWorker(tool: MTPWorkerRunner.HelperTool, arguments: [String]) {
    let started = runner.start(
      tool: tool,
      arguments: arguments,
      onEvent: { [weak self] event in
        Task { @MainActor in
          self?.handleEvent(event)
        }
      },
      onStderrLine: { [weak self] line in
        Task { @MainActor in
          self?.handleStderr(line)
        }
      },
      onExit: { [weak self] status in
        Task { @MainActor in
          self?.handleExit(status)
        }
      }
    )

    if !started {
      isRunning = false
      sleepInhibitor.stop()
      let msg = "Bundled helper '\(tool.rawValue)' was not found. Rebuild the app with 'make app'."
      errorBanner = ErrorBanner(
        code: -1,
        title: "Missing MTP Helper Binary",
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
      statusDetail = "Waiting for MTP device (attempt \(attempt)/\(maxAttempts))..."

    case .device(let model):
      mtpModelName = model
      appendLog(.info, "Connected MTP device: \(model)")

    case .storage(let phase, let id, let freeMB, let maxMB):
      storage = StorageSnapshot(id: id, freeMB: freeMB, maxMB: maxMB)
      if let phase {
        appendLog(.info, "Storage (\(phase)): \(StorageSnapshot.formatMB(freeMB)) free / \(StorageSnapshot.formatMB(maxMB)) total")
      } else {
        appendLog(.info, "Storage: \(StorageSnapshot.formatMB(freeMB)) free / \(StorageSnapshot.formatMB(maxMB)) total")
      }

    case .scanResult(let existingFillers, let maxFillerNum, let updateFiles):
      updateArtifactsDetected = updateFiles
      if existingFillers > 0 {
        appendLog(.info, "Found \(existingFillers) existing FILLER file(s); continuing after FILLER_\(String(format: "%03d", maxFillerNum)).dat.")
      }
      if updateFiles > 0 {
        appendLog(.warning, "Detected \(updateFiles) leftover update*.bin/.partial file(s) in Kindle root! Delete them with Clean Up before going online.")
      }

    case .plan(let targetMB, let chunkMB, let toWriteMB):
      plannedWriteMB = max(0, toWriteMB)
      sessionStartedAt = Date()
      if toWriteMB > 0 {
        statusDetail = "Planned transfer: ~\(StorageSnapshot.formatMB(toWriteMB)) in \(chunkMB) MB chunks (target ~\(targetMB) MB free)."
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
      let summary = totalChunks == 0
        ? "Already full enough (\(finalFreeMB) MB free, target ~\(targetMB) MB)."
        : "Finished! ~\(finalFreeMB) MB free remaining (\(totalCopiedMB) MB written in \(totalChunks) file(s)). Keep FILLER files until jailbreak is complete."
      lastFillSummary = summary
      statusHeadline = "Fill Complete"
      statusDetail = summary
      appendLog(.success, summary)

    case .fileFound(let filename, let itemID, let sizeBytes, let kind):
      cleanEntries.append(DeviceFileEntry(id: itemID, filename: filename, sizeBytes: sizeBytes, kind: kind))

    case .fileDeleted(let filename, let itemID, let ok, _):
      if let idx = cleanEntries.firstIndex(where: { $0.id == itemID }) {
        cleanEntries[idx].deleted = ok
      }
      appendLog(ok ? .success : .error, ok ? "Deleted \(filename) (ID \(itemID))." : "Failed to delete \(filename) (ID \(itemID)).")

    case .cleanDone(let dryRun, let matched, let deleted, let failed, let matchedMB, let freedMB):
      let summary: String
      if dryRun {
        summary = matched == 0
          ? "Preview: no FILLER_* or update*.bin files found."
          : "Preview: found \(matched) file(s) totalling \(StorageSnapshot.formatMB(matchedMB))."
      } else {
        summary = matched == 0
          ? "Nothing to delete — Kindle root is already clean."
          : "Deleted \(deleted) of \(matched) file(s), freed \(StorageSnapshot.formatMB(freedMB)) (\(failed) failed)."
      }
      cleanSummary = summary
      statusHeadline = dryRun ? "Preview Complete" : "Cleanup Complete"
      statusDetail = summary
      appendLog(failed == 0 ? .success : .warning, summary)

    case .entry(let filename, let itemID, let sizeBytes, let kind):
      inspectEntries.append(DeviceFileEntry(id: itemID, filename: filename, sizeBytes: sizeBytes, kind: kind))

    case .lsDone(let count, let fillerCount, let fillerMB, let updateCount):
      updateArtifactsDetected = updateCount
      let summary = "\(count) root item(s): \(fillerCount) filler file(s) (\(StorageSnapshot.formatMB(fillerMB))), \(updateCount) update artifact(s)."
      inspectSummary = summary
      statusHeadline = "Inspection Complete"
      statusDetail = summary
      appendLog(.success, summary)

    case .cancelled:
      statusHeadline = "Cancelled"
      statusDetail = "Operation stopped cleanly and temporary files were removed."
      appendLog(.warning, statusDetail)

    case .error(let code, let message):
      lastReceivedError = true
      errorBanner = makeErrorBanner(code: code, message: message)
      statusHeadline = errorBanner?.title ?? "Error"
      statusDetail = message
      appendLog(.error, "Error (\(code)): \(message)")
    }
  }

  private func handleStderr(_ line: String) {
    // Filter out noisy single-percent progress echoes or redundant Error lines already surfaced via events
    if line.hasPrefix("Error (") { return }
    if !line.isEmpty {
      appendLog(.detail, line)
    }
  }

  private func handleExit(_ status: Int32) {
    isRunning = false
    sleepInhibitor.stop()

    // On Colorsoft & newer Kindles, an MTP session often requires replugging before a second session.
    if detectedKindle != nil && status != 1 && status != 2 {
      needsReplugHint = true
    }

    if status != 0 && status != 130 && !lastReceivedError {
      errorBanner = makeErrorBanner(
        code: Int(status),
        message: "Helper exited unexpectedly with status \(status)."
      )
      statusHeadline = "Operation Failed"
      statusDetail = "Exit code \(status). Check the activity log for details."
      appendLog(.error, "Helper process exited with code \(status).")
    }
    activeAction = nil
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
        title: "No Kindle MTP Device Found",
        message: message,
        hint: "Unplug the USB cable, plug it back in fresh, unlock the Kindle screen, and click Start immediately."
      )
    case 2:
      return ErrorBanner(
        code: code,
        title: "USB Device Busy",
        message: message,
        hint: "Quit OpenMTP, Android File Transfer, or Image Capture, then replug the Kindle and retry."
      )
    case 3:
      return ErrorBanner(
        code: code,
        title: "Storage Unavailable",
        message: message,
        hint: "Make sure the Kindle is awake/unlocked and in USB/MTP mode, then reconnect."
      )
    case 5:
      return ErrorBanner(
        code: code,
        title: "MTP Transfer Interrupted",
        message: message,
        hint: "Unplug and replug the Kindle, then click Start Fill again — numbering and remaining space resume automatically."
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
    logs.append(LogEntry(timestamp: Date(), level: level, message: message))
    if logs.count > 400 {
      logs.removeFirst(logs.count - 400)
    }
  }
}
