// ContentView.swift - Native macOS SwiftUI interface for KindleFill.
// Features a resizable split layout between the active mode pane (including the
// expandable file explorer in Clean Up / Inspect) and the Activity Log.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import AppKit
import SwiftUI

struct ContentView: View {
  @ObservedObject var vm: AppViewModel

  var body: some View {
    VStack(spacing: 12) {
      headerCard

      if vm.showConflictingAppsBanner {
        conflictingAppsBanner
      }

      if vm.connectionState.isReplugRequired && !vm.isRunning {
        replugBanner
      }

      if let error = vm.errorBanner {
        errorBannerView(error)
      }

      if vm.storage != nil {
        storageOverviewCard
      }

      Picker("Mode", selection: $vm.selectedTab) {
        ForEach(AppTab.allCases) { tab in
          Text(tab.rawValue).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .disabled(vm.isRunning)

      resizableContentAndLogArea
    }
    .padding(18)
    .frame(minWidth: 640, idealWidth: 740, maxWidth: .infinity, minHeight: 620, idealHeight: 760, maxHeight: .infinity)
    .alert("Delete Filler & Update Downloads?", isPresented: $vm.showDeleteConfirmation) {
      Button("Cancel", role: .cancel) {}
      Button("Delete", role: .destructive) {
        vm.startClean(dryRun: false)
      }
    } message: {
      Text(
        verbatim: vm.activeTransportIsUMS
          ? "This removes all FILLER_*.dat files and downloaded, not yet installed update packages (update*.bin/.partial) from your mounted Kindle volume. The installed firmware is not changed or downgraded. Only run this after your jailbreak OTA blocker is active."
          : "This removes all FILLER_*.dat files and downloaded, not yet installed update packages (update*.bin/.partial) from your Kindle in a single MTP session. The installed firmware is not changed or downgraded. Only run this after your jailbreak OTA blocker is active."
      )
    }
    .alert(item: $vm.completionPopup) { popup in
      Alert(
        title: Text(popup.title),
        message: Text(popup.message),
        dismissButton: .default(Text("OK"))
      )
    }
  }

  // MARK: - Resizable Split Area (Active Tab + Activity Log)

  // The split state lives in ResizableSplit, so dragging the handle re-renders
  // only the split container, not the whole window or the shared view model.
  private var resizableContentAndLogArea: some View {
    ResizableSplit(showBottom: vm.showLogDrawer) {
      activeTabContent
    } bottom: {
      logDrawerCard(expanded: vm.showLogDrawer)
    }
  }

  @ViewBuilder
  private var activeTabContent: some View {
    switch vm.selectedTab {
    case .fill:
      fillTabView
    case .clean:
      OverflowScrollContainer(minContentHeight: 280) { cleanTabView }
    case .inspect:
      OverflowScrollContainer(minContentHeight: 250) { inspectTabView }
    }
  }

  // MARK: - Header Card

  private var headerAccentColor: Color {
    if vm.isRunning { return .accentColor }
    switch vm.connectionState {
    case .ready: return .green
    case .mounting: return .blue
    case .replugRequired: return .orange
    case .disconnected: return .secondary
    }
  }

  private var headerIconName: String {
    if vm.isRunning { return "arrow.triangle.2.circlepath" }
    switch vm.connectionState {
    case .ready(let usb): return usb.transport.isUMS ? "externaldrive.fill" : "ipad.and.iphone"
    case .mounting: return "externaldrive"
    case .replugRequired: return "cable.connector"
    case .disconnected: return "cable.connector.horizontal"
    }
  }

  private var headerBadgeLabel: String {
    if vm.isRunning { return "ACTIVE" }
    switch vm.connectionState {
    case .ready: return "READY"
    case .mounting: return "MOUNTING"
    case .replugRequired(_, let sawUnplug, _):
      return sawUnplug ? "PLUG IN" : "REPLUG"
    case .disconnected: return "OFFLINE"
    }
  }

  private var headerCard: some View {
    HStack(spacing: 14) {
      ZStack {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(headerAccentColor.opacity(0.15))
          .frame(width: 46, height: 46)

        Image(systemName: headerIconName)
          .font(.system(size: 20, weight: .semibold))
          .foregroundStyle(headerAccentColor)
      }

      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Text("KindleFill")
            .font(.title3.weight(.semibold))
          Text("v0.1.0")
            .font(.caption.monospaced())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12))
            .clipShape(Capsule())
          if let transport = vm.activeTransport {
            Text(transport.shortLabel)
              .font(.system(size: 10, weight: .semibold, design: .monospaced))
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(Color.accentColor.opacity(0.14))
              .foregroundStyle(Color.accentColor)
              .clipShape(Capsule())
          }
        }

        HStack(spacing: 6) {
          Circle()
            .fill(headerAccentColor)
            .frame(width: 8, height: 8)
          Text(vm.headerTitle)
            .font(.subheadline.weight(.medium))
        }

        Text(vm.headerSubtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }

      Spacer()

      VStack(alignment: .trailing, spacing: 6) {
        if vm.isRunning {
          HStack(spacing: 6) {
            ProgressView()
              .controlSize(.small)
            Text(vm.statusHeadline)
              .font(.caption.weight(.semibold))
          }
        } else {
          Text(headerBadgeLabel)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(headerAccentColor.opacity(0.16))
            .foregroundStyle(headerAccentColor)
            .clipShape(Capsule())
        }
      }
    }
    .padding(14)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(headerAccentColor.opacity(0.25), lineWidth: 1)
    )
  }

  // MARK: - Warning Banners

  private var conflictingAppsBanner: some View {
    HStack(alignment: .center, spacing: 10) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
      VStack(alignment: .leading, spacing: 2) {
        Text("Conflicting MTP App Running")
          .font(.subheadline.weight(.semibold))
        Text(
          "Close \(vm.conflictingApps.map(\.name).joined(separator: ", ")) before connecting, or libmtp cannot open the Kindle."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      Spacer()
      ForEach(vm.conflictingApps) { app in
        Button("Quit \(app.name)") {
          vm.quitConflictingApp(app)
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
      }
    }
    .padding(10)
    .background(Color.orange.opacity(0.12))
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
    )
  }

  private var replugBanner: some View {
    let sawUnplug: Bool = {
      if case .replugRequired(_, let unplugged, _) = vm.connectionState {
        return unplugged
      }
      return false
    }()

    return HStack(alignment: .top, spacing: 10) {
      Image(systemName: sawUnplug ? "arrow.down.to.line.circle.fill" : "cable.connector")
        .font(.system(size: 16))
        .foregroundStyle(.orange)
        .padding(.top, 1)

      VStack(alignment: .leading, spacing: 3) {
        Text(sawUnplug ? "Step 2 of 2: Plug Your Kindle Back In" : "Action Complete — Unplug & Replug Required")
          .font(.subheadline.weight(.semibold))
        Text(
          sawUnplug
            ? "Kindle unplugged. Plug the USB cable back in — KindleFill will automatically switch to Ready and unlock all actions."
            : "MTP Kindles such as the Kindle Colorsoft disconnect after every action (Fill, Clean Up, Preview, or Inspect). Unplug and replug the USB cable; buttons unlock automatically once reconnected."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }

      Spacer()

      if !sawUnplug {
        Button("Try Anyway") {
          vm.allowRetryWithoutReplug()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Only for older MTP devices that stay connected across multiple sessions")
      }
    }
    .padding(10)
    .background(Color.orange.opacity(0.11))
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
    )
  }

  private func errorBannerView(_ error: ErrorBanner) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "xmark.octagon.fill")
        .foregroundStyle(.red)
        .padding(.top, 2)
      VStack(alignment: .leading, spacing: 3) {
        Text(error.title)
          .font(.subheadline.weight(.semibold))
        Text(error.message)
          .font(.caption)
        Text(error.hint)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button {
        vm.errorBanner = nil
      } label: {
        Image(systemName: "xmark")
          .font(.caption)
      }
      .buttonStyle(.plain)
    }
    .padding(10)
    .background(Color.red.opacity(0.10))
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.red.opacity(0.3), lineWidth: 1)
    )
  }

  // MARK: - Storage Overview Card

  private var storageOverviewCard: some View {
    Group {
      if let snap = vm.storage, let estFree = vm.liveEstimatedFreeMB {
        let usedFraction =
          snap.maxMB > 0
          ? min(1.0, max(0.0, Double(snap.maxMB - estFree) / Double(snap.maxMB)))
          : 0.0

        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Kindle Storage (Last Measured)")
              .font(.subheadline.weight(.semibold))
            Spacer()
            if vm.updateArtifactsDetected > 0 {
              Label("\(vm.updateArtifactsDetected) update*.bin found", systemImage: "exclamationmark.shield.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.red)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.red.opacity(0.12))
                .clipShape(Capsule())
            }
            Text("\(StorageSnapshot.formatMB(estFree)) free of \(StorageSnapshot.formatMB(snap.maxMB))")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }

          GeometryReader { geo in
            ZStack(alignment: .leading) {
              RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.secondary.opacity(0.18))
              RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(estFree <= 95 ? Color.green : Color.accentColor)
                .frame(width: max(4, geo.size.width * usedFraction))
                .animation(.easeOut(duration: 0.25), value: usedFraction)
            }
          }
          .frame(height: 10)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
      }
    }
  }

  // MARK: - Fill Tab

  private var fillTabView: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Text(
          verbatim: vm.activeTransportIsUMS
            ? "Fills your mounted Kindle volume with \(vm.chunkSizeMB) MB filler files so automatic OTA firmware updates cannot download before jailbreaking (KindleModding recommends 50–90 MB free). Eject the Kindle in Finder before unplugging."
            : "Fills your Kindle with \(vm.chunkSizeMB) MB filler files in a single MTP session so automatic OTA firmware updates cannot download before jailbreaking (KindleModding recommends 50–90 MB free). The files are streamed from sparse temporary files, so no disk space is used on your Mac. Replug USB after every MTP action."
        )
        .font(.caption)
        .foregroundStyle(.secondary)

        // Target free space controls
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Target free space:")
              .font(.subheadline.weight(.medium))
            Spacer()
            Text("~\(vm.targetFreeMB) MB")
              .font(.subheadline.monospacedDigit().weight(.semibold))
          }

          HStack(spacing: 8) {
            presetButton(title: "60 MB", value: 60)
            presetButton(title: "80 MB (Recommended)", value: 80)
            presetButton(title: "90 MB", value: 90)
            Spacer()
            Stepper("", value: $vm.targetFreeMB, in: 20...512, step: 10)
              .labelsHidden()
              .disabled(vm.isRunning)
          }
        }

        Divider()

        // Chunk size & sleep toggle
        HStack(spacing: 16) {
          HStack(spacing: 8) {
            Text("Chunk size:")
              .font(.subheadline.weight(.medium))
            Picker("Chunk Size", selection: $vm.chunkSizeMB) {
              Text("256 MB").tag(256)
              Text("512 MB").tag(512)
              Text("1024 MB").tag(1024)
            }
            .labelsHidden()
            .frame(width: 110)
            .disabled(vm.isRunning)
          }

          Spacer()

          Toggle("Keep Mac awake", isOn: $vm.keepMacAwake)
            .font(.subheadline)
            .disabled(vm.isRunning)
        }

        // Live progress panel when filling
        if vm.isRunning, case .fill = vm.activeAction {
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text(
                vm.currentChunkName.isEmpty
                  ? vm.statusDetail : "Writing \(vm.currentChunkName) (\(vm.currentChunkPct)%)"
              )
              .font(.subheadline.weight(.medium))
              Spacer()
              if vm.transferSpeedMBps > 0.1 {
                Text(String(format: "%.1f MB/s • %@", vm.transferSpeedMBps, vm.estimatedTimeRemaining))
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
            }

            ProgressView(value: vm.plannedWriteMB > 0 ? vm.overallFillProgress : 0, total: 1.0)
              .progressViewStyle(.linear)

            HStack {
              Text(verbatim: "\(vm.copiedMB) / \(vm.plannedWriteMB) MB written (\(vm.chunksWritten) file(s))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
              Spacer()
              Text(String(format: "%.0f%%", vm.overallFillProgress * 100.0))
                .font(.caption.monospacedDigit().weight(.semibold))
            }
          }
          .padding(12)
          .background(Color.accentColor.opacity(0.08))
          .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if let summary = vm.lastFillSummary {
          HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(.green)
            Text(summary)
              .font(.caption)
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.green.opacity(0.10))
          .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }

        // Action buttons
        HStack {
          if vm.isRunning {
            Button(role: .destructive) {
              vm.cancelCurrentOperation()
            } label: {
              Label("Stop Transfer", systemImage: "stop.fill")
                .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(.red)
          } else {
            Button {
              vm.startFill()
            } label: {
              Label(actionButtonLabel("Fill Kindle Storage"), systemImage: "externaldrive.fill.badge.plus")
                .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(!vm.canStartAction)
          }
        }
      }
      .padding(14)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }

  private func actionButtonLabel(_ base: String) -> String {
    switch vm.connectionState {
    case .ready:
      return base
    case .mounting:
      return "Waiting for Kindle Volume to Mount…"
    case .replugRequired(_, let sawUnplug, _):
      return sawUnplug ? "Plug Kindle Back In to Continue" : "Unplug & Replug Kindle to Continue"
    case .disconnected:
      return "Connect Kindle via USB"
    }
  }

  private func presetButton(title: String, value: Int) -> some View {
    Button(title) {
      vm.targetFreeMB = value
    }
    .controlSize(.small)
    .buttonStyle(.bordered)
    .tint(vm.targetFreeMB == value ? .accentColor : .secondary)
    .disabled(vm.isRunning)
  }

  // MARK: - Clean Tab

  private var cleanTabView: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        verbatim: vm.activeTransportIsUMS
          ? "Removes all FILLER_*.dat files and any downloaded, not yet installed update packages (update*.bin / .partial) from your mounted Kindle root. It does not change or downgrade the installed firmware. Run this after your jailbreak and OTA blocker are active."
          : "Removes all FILLER_*.dat files and any downloaded, not yet installed update packages (update*.bin / .partial) from the Kindle root in a single MTP session. It does not change or downgrade the installed firmware. Run this after your jailbreak and OTA blocker are active. Remember to replug USB after Preview before deleting."
      )
      .font(.caption)
      .foregroundStyle(.secondary)

      HStack(spacing: 10) {
        Button {
          vm.startClean(dryRun: true)
        } label: {
          Label("Preview (Dry Run)", systemImage: "eye")
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .buttonStyle(.bordered)
        .disabled(!vm.canStartAction)

        if vm.isRunning {
          Button(role: .destructive) {
            vm.cancelCurrentOperation()
          } label: {
            Label("Stop", systemImage: "stop.fill")
              .frame(maxWidth: .infinity)
          }
          .controlSize(.large)
          .buttonStyle(.borderedProminent)
          .tint(.red)
        } else {
          Button(role: .destructive) {
            vm.showDeleteConfirmation = true
          } label: {
            Label("Delete Filler & Update Downloads", systemImage: "trash.fill")
              .frame(maxWidth: .infinity)
          }
          .controlSize(.large)
          .buttonStyle(.borderedProminent)
          .tint(.red)
          .disabled(!vm.canStartAction)
        }
      }

      if let summary = vm.cleanSummary {
        Text(summary)
          .font(.caption.weight(.medium))
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.green.opacity(0.10))
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      }

      fileListView(
        entries: vm.cleanEntries,
        showDeletedState: true,
        emptyPlaceholder: cleanPlaceholder
      )
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }

  // MARK: - Inspect Tab

  private var inspectTabView: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        verbatim: vm.activeTransportIsUMS
          ? "Lists root files and folders on your mounted Kindle volume, counts existing FILLER_*.dat files, and checks for downloaded update packages (update*.bin)."
          : "Lists root files and folders on your Kindle, counts existing FILLER_*.dat files, and checks for downloaded update packages (update*.bin) in one MTP session. Unplug and replug USB afterward before running Fill or Clean Up."
      )
      .font(.caption)
      .foregroundStyle(.secondary)

      Button {
        vm.startInspect()
      } label: {
        Label(actionButtonLabel("Inspect Kindle Root"), systemImage: "magnifyingglass")
          .frame(maxWidth: .infinity)
      }
      .controlSize(.large)
      .buttonStyle(.borderedProminent)
      .disabled(!vm.canStartAction)

      if let summary = vm.inspectSummary {
        Text(summary)
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
      }

      fileListView(
        entries: vm.inspectEntries,
        showDeletedState: false,
        emptyPlaceholder: inspectPlaceholder
      )
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }

  // Placeholder for an empty list: explains whether the action is still running,
  // already ran without results, or has not been run yet.
  private var cleanPlaceholder: String {
    if case .clean = vm.activeAction, vm.isRunning { return "Scanning Kindle root…" }
    if vm.cleanSummary != nil { return "No filler files or downloaded update packages found." }
    return "Run Preview (Dry Run) to list filler files and downloaded update packages."
  }

  private var inspectPlaceholder: String {
    if case .inspect = vm.activeAction, vm.isRunning { return "Scanning Kindle root…" }
    if vm.inspectSummary != nil { return "The Kindle root contains no files or folders." }
    return "Click Inspect Kindle Root to view files and folders on your Kindle."
  }

  private func fileListView(
    entries: [DeviceFileEntry],
    showDeletedState: Bool,
    emptyPlaceholder: String
  ) -> some View {
    Group {
      if entries.isEmpty {
        VStack {
          Spacer()
          Text(emptyPlaceholder)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
          Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(entries) { entry in
              HStack(spacing: 8) {
                Image(systemName: iconName(for: entry.kind))
                  .foregroundStyle(color(for: entry.kind))
                  .frame(width: 16)
                Text(entry.filename)
                  .font(.system(.caption, design: .monospaced))
                  .strikethrough(showDeletedState && entry.deleted)
                  .lineLimit(1)
                Spacer()
                if entry.kind == .filler || entry.kind == .update {
                  Text(entry.kind.badgeLabel)
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(color(for: entry.kind).opacity(0.15))
                    .foregroundStyle(color(for: entry.kind))
                    .clipShape(Capsule())
                }
                Text(entry.formattedSize)
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              .padding(.horizontal, 8)
              .padding(.vertical, 4)
              .background(Color.primary.opacity(0.03))
              .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
          }
          .padding(6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(Color(nsColor: .textBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }

  private func iconName(for kind: DeviceFileKind) -> String {
    switch kind {
    case .filler: return "doc.zipper"
    case .update: return "exclamationmark.triangle.fill"
    case .folder: return "folder.fill"
    case .other: return "doc.fill"
    }
  }

  private func color(for kind: DeviceFileKind) -> Color {
    switch kind {
    case .filler: return .blue
    case .update: return .red
    case .folder: return .secondary
    case .other: return .secondary
    }
  }

  // MARK: - Activity Log Drawer

  private func logDrawerCard(expanded: Bool) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Button {
          withAnimation(.easeInOut(duration: 0.15)) {
            vm.showLogDrawer.toggle()
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
              .font(.caption.weight(.semibold))
            Text("Activity Log (\(vm.logs.count))")
              .font(.subheadline.weight(.semibold))
          }
        }
        .buttonStyle(.plain)

        Spacer()

        if expanded {
          Button("Log File") {
            vm.revealLogFileInFinder()
          }
          .controlSize(.mini)
          .buttonStyle(.bordered)
          .help("Reveal persistent kindlefill.log in Finder")

          Button("Copy") {
            vm.copyLogsToPasteboard()
          }
          .controlSize(.mini)
          .buttonStyle(.bordered)
          .disabled(vm.logs.isEmpty)

          Button("Clear") {
            vm.clearLogs()
          }
          .controlSize(.mini)
          .buttonStyle(.bordered)
          .disabled(vm.logs.isEmpty)
        }
      }

      if expanded {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
              if vm.logs.isEmpty {
                Text("No activity yet. Plug in your Kindle and start an operation.")
                  .font(.system(.caption, design: .monospaced))
                  .foregroundStyle(.secondary)
              } else {
                ForEach(vm.logs) { entry in
                  HStack(alignment: .top, spacing: 6) {
                    Text(entry.formattedTime)
                      .foregroundStyle(.secondary)
                    Text(entry.message)
                      .foregroundStyle(logColor(entry.level))
                      .textSelection(.enabled)
                  }
                  .font(.system(size: 11, design: .monospaced))
                  .id(entry.id)
                }
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color(nsColor: .textBackgroundColor))
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
          )
          .onChange(of: vm.logs.count) { _ in
            if let last = vm.logs.last {
              proxy.scrollTo(last.id, anchor: .bottom)
            }
          }
        }
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil, alignment: .topLeading)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }

  private func logColor(_ level: LogLevel) -> Color {
    switch level {
    case .info: return .primary
    case .success: return .green
    case .warning: return .orange
    case .error: return .red
    case .detail: return .secondary
    }
  }
}

// MARK: - Resizable Split

/// Vertical split between the active mode pane and the Activity Log.
/// Drag and hover state live here, not on AppViewModel, so dragging the handle
/// re-renders only this container instead of the whole window.
private struct ResizableSplit<Top: View, Bottom: View>: View {
  let showBottom: Bool
  let top: Top
  let bottom: Bottom

  @AppStorage("kindlefill.splitFraction") private var splitFraction: Double = 0.62
  @State private var dragStartTop: CGFloat?
  @State private var isHovering = false
  @State private var cursorPushed = false

  private let dividerHeight: CGFloat = 12
  private let collapsedGap: CGFloat = 10

  init(showBottom: Bool, @ViewBuilder top: () -> Top, @ViewBuilder bottom: () -> Bottom) {
    self.showBottom = showBottom
    self.top = top()
    self.bottom = bottom()
  }

  private struct Metrics {
    let avail: CGFloat
    let top: CGFloat
    let log: CGFloat
    let minTop: CGFloat
    let minLog: CGFloat
  }

  private func metrics(total: CGFloat) -> Metrics {
    let avail = max(1, total - dividerHeight)
    let minTop = min(210, avail * 0.45)
    let minLog = min(110, avail * 0.45)
    let top = min(max(avail * CGFloat(splitFraction), minTop), avail - minLog)
    return Metrics(avail: avail, top: top, log: max(minLog, avail - top), minTop: minTop, minLog: minLog)
  }

  var body: some View {
    GeometryReader { geo in
      let m = metrics(total: geo.size.height)
      VStack(spacing: 0) {
        // One pane instance for both log states, so toggling the log keeps
        // the pane's scroll positions instead of rebuilding it.
        top
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .frame(height: showBottom ? m.top : nil)

        if showBottom {
          handle(metrics: m)
        } else {
          Color.clear.frame(height: collapsedGap)
        }

        bottom
          .frame(maxWidth: .infinity)
          .frame(height: showBottom ? m.log : nil)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var highlighted: Bool { isHovering || dragStartTop != nil }

  private func handle(metrics m: Metrics) -> some View {
    ZStack {
      Color.clear
      HStack(spacing: 8) {
        Rectangle()
          .fill(Color.primary.opacity(highlighted ? 0.18 : 0.08))
          .frame(height: 1)
        Capsule()
          .fill(Color.secondary.opacity(highlighted ? 0.85 : 0.45))
          .frame(width: 38, height: 4)
        Rectangle()
          .fill(Color.primary.opacity(highlighted ? 0.18 : 0.08))
          .frame(height: 1)
      }
      .padding(.horizontal, 6)
    }
    .frame(height: dividerHeight)
    .contentShape(Rectangle())
    .onHover { hovering in
      isHovering = hovering
      updateCursor(active: hovering || dragStartTop != nil)
    }
    .onDisappear {
      // The handle can vanish while hovered or dragged; never leave the cursor pushed.
      isHovering = false
      dragStartTop = nil
      updateCursor(active: false)
    }
    .gesture(
      // Global space: the handle moves during the drag, so local translation would drift.
      DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { value in
          // Move relative to the grab point so the divider does not jump on drag start.
          let start = dragStartTop ?? m.top
          if dragStartTop == nil {
            dragStartTop = start
            updateCursor(active: true)
          }
          let newTop = min(max(start + value.translation.height, m.minTop), m.avail - m.minLog)
          splitFraction = Double(newTop / m.avail)
        }
        .onEnded { _ in
          dragStartTop = nil
          updateCursor(active: isHovering)
        }
    )
    .help("Drag up or down to resize the panel split")
  }

  /// Keeps exactly one resize cursor on the NSCursor stack while hovered or dragging.
  private func updateCursor(active: Bool) {
    if active && !cursorPushed {
      NSCursor.resizeUpDown.push()
      cursorPushed = true
    } else if !active && cursorPushed {
      NSCursor.pop()
      cursorPushed = false
    }
  }
}

// MARK: - Overflow Scroll Container

/// Fills its slot normally. When the slot is shorter than `minContentHeight`,
/// keeps the content at that height and makes it scroll, so no control is clipped
/// or drawn under the Activity Log.
private struct OverflowScrollContainer<Content: View>: View {
  let minContentHeight: CGFloat
  let content: Content

  init(minContentHeight: CGFloat, @ViewBuilder content: () -> Content) {
    self.minContentHeight = minContentHeight
    self.content = content()
  }

  var body: some View {
    GeometryReader { geo in
      ScrollView(.vertical) {
        content
          .frame(width: geo.size.width, height: max(geo.size.height, minContentHeight))
      }
      .scrollDisabled(geo.size.height >= minContentHeight)
    }
  }
}
