// ContentView.swift - Native macOS SwiftUI interface for KindleFill.
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Jo-ReverseLab

import SwiftUI

struct ContentView: View {
  @ObservedObject var vm: AppViewModel

  var body: some View {
    VStack(spacing: 14) {
      headerCard

      if !vm.conflictingApps.isEmpty {
        conflictingAppsBanner
      }

      if vm.needsReplugHint && !vm.isRunning {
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

      Group {
        switch vm.selectedTab {
        case .fill:
          fillTabView
        case .clean:
          cleanTabView
        case .inspect:
          inspectTabView
        }
      }

      logDrawerCard
    }
    .padding(18)
    .frame(minWidth: 620, idealWidth: 660, minHeight: 640, idealHeight: 720)
    .alert("Delete Filler & Update Files?", isPresented: $vm.showDeleteConfirmation) {
      Button("Cancel", role: .cancel) {}
      Button("Delete Files", role: .destructive) {
        vm.startClean(dryRun: false)
      }
    } message: {
      Text("This removes all FILLER_*.dat files and leftover update*.bin/.partial files from your Kindle in a single MTP session. Only run this after your jailbreak OTA blocker is active.")
    }
  }

  // MARK: - Header Card

  private var headerCard: some View {
    HStack(spacing: 14) {
      ZStack {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(vm.detectedKindle != nil ? Color.green.opacity(0.14) : Color.secondary.opacity(0.12))
          .frame(width: 46, height: 46)

        Image(systemName: vm.detectedKindle != nil ? "ipad.and.iphone" : "cable.connector.horizontal")
          .font(.system(size: 20, weight: .semibold))
          .foregroundStyle(vm.detectedKindle != nil ? Color.green : Color.secondary)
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
        }

        HStack(spacing: 6) {
          Circle()
            .fill(vm.detectedKindle != nil ? Color.green : Color.orange)
            .frame(width: 8, height: 8)
          Text(vm.deviceDisplayName)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }

      Spacer()

      VStack(alignment: .trailing, spacing: 4) {
        if vm.isRunning {
          HStack(spacing: 6) {
            ProgressView()
              .controlSize(.small)
            Text(vm.statusHeadline)
              .font(.subheadline.weight(.medium))
          }
        } else {
          Button {
            vm.refreshEnvironment()
          } label: {
            Label("Refresh USB", systemImage: "arrow.clockwise")
              .font(.caption)
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .help("Passively check macOS USB registry without opening an MTP session")
        }
      }
    }
    .padding(14)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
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
        Text("Close \(vm.conflictingApps.map(\.name).joined(separator: ", ")) before connecting, or libmtp cannot open the Kindle.")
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
    HStack(spacing: 10) {
      Image(systemName: "cable.connector")
        .foregroundStyle(.blue)
      Text("Single-session tip: On Kindle Colorsoft and newer MTP Kindles, unplug and replug USB before starting another session.")
        .font(.caption)
        .foregroundStyle(.secondary)
      Spacer()
      Button("Dismiss") {
        vm.needsReplugHint = false
      }
      .buttonStyle(.plain)
      .font(.caption.weight(.medium))
      .foregroundStyle(.blue)
    }
    .padding(10)
    .background(Color.blue.opacity(0.09))
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        let usedFraction = snap.maxMB > 0
          ? min(1.0, max(0.0, Double(snap.maxMB - estFree) / Double(snap.maxMB)))
          : 0.0

        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Kindle Storage")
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
    VStack(alignment: .leading, spacing: 14) {
      Text("Fills your Kindle with sparse 512 MB filler files in a single MTP session so automatic OTA firmware updates cannot download before jailbreaking (KindleModding recommends 50–90 MB free).")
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

        Toggle("Keep Mac awake (caffeinate)", isOn: $vm.keepMacAwake)
          .font(.subheadline)
          .disabled(vm.isRunning)
      }

      // Live progress panel when filling
      if vm.isRunning, case .fill = vm.activeAction {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(vm.currentChunkName.isEmpty ? vm.statusDetail : "Writing \(vm.currentChunkName) (\(vm.currentChunkPct)%)")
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
            Text("\(vm.copiedMB) / \(vm.plannedWriteMB) MB written (\(vm.chunksWritten) file(s))")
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
            Label("Fill Kindle Storage", systemImage: "externaldrive.fill.badge.plus")
              .frame(maxWidth: .infinity)
          }
          .controlSize(.large)
          .buttonStyle(.borderedProminent)
        }
      }
    }
    .padding(14)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    )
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
      Text("Removes all FILLER_*.dat files and any leftover update*.bin / .partial files from the Kindle root in a single MTP session. Run this after your jailbreak and OTA blocker are installed.")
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
        .disabled(vm.isRunning)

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
            Label("Delete Filler & Updates", systemImage: "trash.fill")
              .frame(maxWidth: .infinity)
          }
          .controlSize(.large)
          .buttonStyle(.borderedProminent)
          .tint(.red)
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

      if !vm.cleanEntries.isEmpty {
        fileListView(entries: vm.cleanEntries, showDeletedState: true)
      }
    }
    .padding(14)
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
      Text("Lists root files and folders on your Kindle, counts existing FILLER_*.dat files, and checks for pending update*.bin files in one MTP session.")
        .font(.caption)
        .foregroundStyle(.secondary)

      Button {
        vm.startInspect()
      } label: {
        Label("Inspect Kindle Root", systemImage: "magnifyingglass")
          .frame(maxWidth: .infinity)
      }
      .controlSize(.large)
      .buttonStyle(.borderedProminent)
      .disabled(vm.isRunning)

      if let summary = vm.inspectSummary {
        Text(summary)
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
      }

      if !vm.inspectEntries.isEmpty {
        fileListView(entries: vm.inspectEntries, showDeletedState: false)
      }
    }
    .padding(14)
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    )
  }

  private func fileListView(entries: [DeviceFileEntry], showDeletedState: Bool) -> some View {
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
    }
    .frame(maxHeight: 150)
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

  private var logDrawerCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Button {
          withAnimation(.easeInOut(duration: 0.15)) {
            vm.showLogDrawer.toggle()
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: vm.showLogDrawer ? "chevron.down" : "chevron.right")
              .font(.caption.weight(.semibold))
            Text("Activity Log (\(vm.logs.count))")
              .font(.subheadline.weight(.semibold))
          }
        }
        .buttonStyle(.plain)

        Spacer()

        if vm.showLogDrawer {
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

      if vm.showLogDrawer {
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
          .frame(minHeight: 110, maxHeight: 180)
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
