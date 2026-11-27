// MTPWorkerRunner.swift - Launches bundled single-session C MTP helper tools
// and streams structured EVENT: lines and stderr output back to the GUI.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import Foundation

final class MTPWorkerRunner: @unchecked Sendable {
  private let queue = DispatchQueue(label: "io.github.jo-reverselab.kindlefill.worker")
  private var process: Process?
  private var stdoutBuffer = ""
  private var stderrBuffer = ""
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

    queue.sync {
      self.process = proc
      self.stdoutBuffer = ""
      self.stderrBuffer = ""
      self.cancelScheduled = false
    }

    stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      guard !data.isEmpty, let self = self else { return }
      if let chunk = String(data: data, encoding: .utf8) {
        self.queue.async {
          self.stdoutBuffer.append(chunk)
          while let nl = self.stdoutBuffer.firstIndex(of: "\n") {
            let line = String(self.stdoutBuffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
            self.stdoutBuffer.removeSubrange(...nl)
            if let event = WorkerEventParser.parse(line: line) {
              onEvent(event)
            }
          }
        }
      }
    }

    stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      guard !data.isEmpty, let self = self else { return }
      if let chunk = String(data: data, encoding: .utf8) {
        self.queue.async {
          self.stderrBuffer.append(chunk)
          while let nl = self.stderrBuffer.firstIndex(of: "\n") {
            let line = String(self.stderrBuffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
            self.stderrBuffer.removeSubrange(...nl)
            if !line.isEmpty {
              onStderrLine(line)
            }
          }
        }
      }
    }

    proc.terminationHandler = { [weak self] terminated in
      stdoutPipe.fileHandleForReading.readabilityHandler = nil
      stderrPipe.fileHandleForReading.readabilityHandler = nil

      // Drain any remaining buffered bytes
      let remOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
      let remErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()

      self?.queue.async {
        if let s = String(data: remOut, encoding: .utf8), !s.isEmpty {
          self?.stdoutBuffer.append(s)
        }
        if let buf = self?.stdoutBuffer, !buf.isEmpty {
          for raw in buf.split(separator: "\n") {
            let line = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if let event = WorkerEventParser.parse(line: line) {
              onEvent(event)
            }
          }
          self?.stdoutBuffer = ""
        }

        if let s = String(data: remErr, encoding: .utf8), !s.isEmpty {
          self?.stderrBuffer.append(s)
        }
        if let buf = self?.stderrBuffer, !buf.isEmpty {
          for raw in buf.split(separator: "\n") {
            let line = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty {
              onStderrLine(line)
            }
          }
          self?.stderrBuffer = ""
        }

        self?.process = nil
        onExit(terminated.terminationStatus)
      }
    }

    do {
      try proc.run()
      return true
    } catch {
      queue.sync { self.process = nil }
      return false
    }
  }

  func cancel() {
    queue.async { [weak self] in
      guard let self = self, let proc = self.process, proc.isRunning else { return }
      proc.terminate()  // Sends SIGTERM so C tool aborts libmtp and removes /tmp file

      if !self.cancelScheduled {
        self.cancelScheduled = true
        let pid = proc.processIdentifier
        self.queue.asyncAfter(deadline: .now() + 2.5) {
          if proc.isRunning {
            kill(pid, SIGKILL)
          }
        }
      }
    }
  }
}
