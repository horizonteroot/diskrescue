import DiskCore
import ServiceManagement
import SwiftUI

/// What the menu bar shows: a disk symbol, a warning when space is low,
/// and optionally the free space.
struct MenuBarLabel: View {
    @Environment(DiskMonitor.self) private var monitor
    @AppStorage(SettingsKey.showFreeSpaceInMenuBar) private var showFreeSpace = true

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: monitor.isLow ? "exclamationmark.triangle.fill" : "internaldrive")
            if showFreeSpace, let volume = monitor.volume {
                Text(verbatim: formatBytesShort(volume.available))
            }
        }
    }
}

/// The panel that opens from the menu bar item.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(DiskMonitor.self) private var monitor
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsKey.lastScanDate) private var lastScanDate = 0.0
    @AppStorage(SettingsKey.lastScanRegenerable) private var lastScanRegenerable = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let volume = monitor.volume {
                let fraction = volume.total > 0 ? Double(volume.used) / Double(volume.total) : 0
                let tint = monitor.isLow ? Color(red: 0.88, green: 0.32, blue: 0.24) : MapCategory.userFiles.color
                HStack(spacing: 14) {
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.10), lineWidth: 9)
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(tint.gradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(verbatim: fraction.formatted(.percent.precision(.fractionLength(0))))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                    }
                    .frame(width: 62, height: 62)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: L("%@ free", formatBytes(volume.available)))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text(verbatim: L("%@ used of %@", formatBytes(volume.used), formatBytes(volume.total)))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if monitor.isLow {
                    Label {
                        Text(verbatim: L("Free space is under %@.", formatBytes(monitor.threshold)))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(tint)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 3) {
                if lastScanDate > 0 {
                    Text(verbatim: L("Last scan: %@", Self.relative(Date(timeIntervalSince1970: lastScanDate))))
                        .font(.callout)
                    if lastScanRegenerable > 0 {
                        Text(verbatim: L("%@ can be removed at no risk", formatBytes(Int64(lastScanRegenerable))))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(MapCategory.safe.color)
                    }
                } else {
                    Text("No scan yet. Scan the disk to see what can be removed.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 6) {
                Button {
                    showMainWindow()
                    if model.phase != .scanning { model.scan("/") }
                } label: {
                    Label("Scan Whole Disk", systemImage: "sparkle.magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Button {
                    showMainWindow()
                } label: {
                    Text("Open DiskRescue").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            }

            Divider()

            HStack {
                Button("Settings…") {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.link)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { monitor.refresh() }
    }

    private func showMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    static func relative(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 { return L("just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(DiskMonitor.self) private var monitor
    @AppStorage(SettingsKey.showMenuBarIcon) private var showMenuBarIcon = true
    @AppStorage(SettingsKey.showFreeSpaceInMenuBar) private var showFreeSpace = true
    @AppStorage(SettingsKey.lowSpaceAlert) private var lowSpaceAlert = true
    @AppStorage(SettingsKey.lowSpaceThresholdGB) private var thresholdGB = 20
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Show DiskRescue in the menu bar", isOn: $showMenuBarIcon)
                Toggle("Show the free space next to the icon", isOn: $showFreeSpace)
                    .disabled(!showMenuBarIcon)
                Toggle("Open DiskRescue when you log in", isOn: $opensAtLogin)
                if let loginError {
                    Text(verbatim: loginError)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                Text("With the menu bar item on, DiskRescue keeps running after its window is closed, so it can watch the free space.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Toggle("Notify me when free space runs low", isOn: $lowSpaceAlert)
                Picker("Alert when less than this is free", selection: $thresholdGB) {
                    ForEach([5, 10, 20, 30, 50, 100], id: \.self) { value in
                        Text(verbatim: "\(value) GB").tag(value)
                    }
                }
            } footer: {
                Text("The warning in the menu bar always follows this limit. Notifications also need to be allowed for DiskRescue in System Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: thresholdGB) { monitor.refresh() }
        .onChange(of: lowSpaceAlert) {
            if lowSpaceAlert { monitor.requestNotificationPermission() }
            monitor.refresh()
        }
        .onChange(of: opensAtLogin) {
            let service = SMAppService.mainApp
            guard opensAtLogin != (service.status == .enabled) else { return }
            do {
                if opensAtLogin {
                    try service.register()
                } else {
                    try service.unregister()
                }
                loginError = nil
            } catch {
                loginError = L("macOS did not accept the change. Move DiskRescue to the Applications folder and try again.")
                opensAtLogin = service.status == .enabled
            }
        }
    }
}
