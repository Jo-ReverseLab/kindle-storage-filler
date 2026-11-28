// MTPWorkerRunner.swift - Launches the bundled C helper tools (MTP or USB Mass
// Storage) and streams their structured EVENT: lines and stderr output back to
// the GUI.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import Foundation

final class MTPWorkerRunner: @unchecked Sendable {
  /// Serial queue that owns all mutable state and delivers every callback in order.
  private let queue = DispatchQueue(label: "io.github.jo-reverselab.kindlefill.worker")
  private var process: Process?
  private var cancelScheduled = false

  enum HelperTool: String {
    case fill = "kindlefill"
    case clean = "kindleclean"
    case list = "kindlels"
  }

  static func resolveHelperURL(for tool: HelperTool) -> URL? {
    let fm = FileManager.default
    var candidates: [URL] = []

    // 1. Inside KindleFill.app/Contents/Helpers/
    candidates.append(
      Bundle.main.bundleURL
        .appendingPathComponent("Contents/Helpers", isDirectory: true)
        .appendingPathComponent(tool.rawValue)
    )

    // 2. Sibling to executable (e.g. build/ directory)
    if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
      candidates.append(execDir.appendingPathComponent(tool.rawValue))
      candidates.append(
        execDir
          .deletingLastPathComponent()
          .appendingPathComponent("Helpers", isDirectory: true)
          .appendingPathComponent(tool.rawValue)
      )
    }

    // 3. Development fallback relative to current directory. Debug builds only:
    // a release build must never run a helper from wherever it was launched.
    #if DEBUG
      let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
      candidates.append(cwd.appendingPathComponent("build/\(tool.rawValue)"))
      candidates.append(cwd.appendingPathComponent("mtp-core/\(tool.rawValue)"))
    #endif

    for url in candidates {
      if fm.isExecutableFile(atPath: url.path) {
        return url
      }
    }
    return nil
  }

  /// Starts a helper. All callbacks run on one serial queue in the order the
  /// helper produced them, and `onExit` always comes last, after both output
  /// streams have been read to the end.
  func start(
    tool: HelperTool,
    arguments: [String],
    onEvent: @escaping @Sendable (WorkerEvent) -> Void,
    onStderrLine: @escaping @Sendable (String) -> Void,
    onExit: @escaping @Sendable (Int32) -> Void
  ) -> Bool {
    guard let helperURL = Self.resolveHelperURL(for: tool) else {
      return false
    }

    let proc = Process()
    proc.executableURL = helperURL
    proc.arguments = arguments

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    proc.standardOutput = stdoutPipe
    proc.standardError = stderrPipe

    let finished = DispatchGroup()
    finished.enter()  // process exit
    proc.terminationHandler = { _ in finished.leave() }

    queue.sync {
      self.process = proc
      self.cancelScheduled = false
    }

    do {
      try proc.run()
    } catch {
      queue.sync { self.process = nil }
      return false
    }

    readLines(from: stdoutPipe.fileHandleForReading, group: finished) { line in
      if let event = WorkerEventParser.parse(line: line) {
        onEvent(event)
      }
    }
    readLines(from: stderrPipe.fileHandleForReading, group: finished) { line in
      if !line.isEmpty {
        onStderrLine(line)
      }
    }

    finished.notify(queue: queue) { [weak self] in
      self?.process = nil
      onExit(proc.terminationStatus)
    }
    return true
  }

  /// Reads a pipe until EOF on a background thread. Bytes are split on "\n"
  /// before decoding, so a multibyte UTF-8 character that straddles two reads
  /// never makes a line (and its EVENT) disappear.
  private func readLines(
    from handle: FileHandle,
    group: DispatchGroup,
    onLine: @escaping @Sendable (String) -> Void
  ) {
    group.enter()
    let queue = self.queue
    DispatchQueue.global(qos: .userInitiated).async {
      var buffer = Data()
      func flushLine(_ lineData: Data) {
        let text = String(decoding: lineData, as: UTF8.self)
          .trimmingCharacters(in: .whitespacesAndNewlines)
        queue.sync { onLine(text) }
      }
      while true {
        let chunk = handle.availableData
        if chunk.isEmpty { break }  // EOF
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
          let lineData = buffer[buffer.startIndex..<newline]
          buffer.removeSubrange(buffer.startIndex...newline)
          flushLine(Data(lineData))
        }
      }
      if !buffer.isEmpty {
        flushLine(buffer)
      }
      group.leave()
    }
  }

  var isRunning: Bool {
    queue.sync { process?.isRunning == true }
  }

  /// Sends SIGTERM so the helper aborts the transfer and removes its unfinished
  /// file; escalates to SIGKILL if it has not exited after `killAfter` seconds.
  func cancel(killAfter: TimeInterval = 10) {
    queue.async { [weak self] in
      guard let self = self, let proc = self.process, proc.isRunning else { return }
      proc.terminate()

      if !self.cancelScheduled {
        self.cancelScheduled = true
        let pid = proc.processIdentifier
        self.queue.asyncAfter(deadline: .now() + killAfter) {
          if proc.isRunning {
            kill(pid, SIGKILL)
          }
        }
      }
    }
  }
}
