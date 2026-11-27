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
    true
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
