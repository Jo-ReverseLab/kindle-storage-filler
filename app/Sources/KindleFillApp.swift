// KindleFillApp.swift - SwiftUI macOS application entry point.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var viewModel: AppViewModel?

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // While a helper is running, closing the window must not quit the app and
    // kill the transfer mid-file. Clicking the Dock icon opens the window again.
    MainActor.assumeIsolated { viewModel?.isRunning != true }
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    MainActor.assumeIsolated {
      guard let viewModel, viewModel.isRunning else { return .terminateNow }

      let alert = NSAlert()
      alert.messageText = "Stop the running operation and quit?"
      alert.informativeText =
        "KindleFill stops the helper cleanly first, so no unfinished file is left on the Kindle."
      alert.addButton(withTitle: "Stop and Quit")
      alert.addButton(withTitle: "Keep Running")
      guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }

      viewModel.stopForQuit {
        NSApp.reply(toApplicationShouldTerminate: true)
      }
      return .terminateLater
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    MainActor.assumeIsolated {
      viewModel?.handleAppWillTerminate()
    }
  }
}

@main
struct KindleFillApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
  @StateObject private var viewModel = AppViewModel()

  var body: some Scene {
    WindowGroup("KindleFill") {
      ContentView(vm: viewModel)
        .onAppear {
          appDelegate.viewModel = viewModel
        }
    }
    .windowResizability(.contentMinSize)
    .commands {
      CommandGroup(replacing: .newItem) {}
    }
  }
}
