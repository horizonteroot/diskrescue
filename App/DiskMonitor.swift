import DiskCore
import Observation
import SwiftUI
import UserNotifications

/// Names of the values kept in the user defaults.
enum SettingsKey {
    static let showMenuBarIcon = "showMenuBarIcon"
    static let showFreeSpaceInMenuBar = "showFreeSpaceInMenuBar"
    static let lowSpaceAlert = "lowSpaceAlert"
    static let lowSpaceThresholdGB = "lowSpaceThresholdGB"
    static let lastLowSpaceAlert = "lastLowSpaceAlert"
    static let lastScanDate = "lastScanDate"
    static let lastScanRegenerable = "lastScanRegenerable"

    static let defaults: [String: Any] = [
        showMenuBarIcon: true,
        showFreeSpaceInMenuBar: true,
        lowSpaceAlert: true,
        lowSpaceThresholdGB: 20,
    ]
}

/// Watches the free space of the startup disk for the menu bar item and
/// posts a notification when it falls under the threshold the user chose.
@MainActor
@Observable
final class DiskMonitor {
    private(set) var volume = VolumeInfo.startupDisk()
    private(set) var isLow = false

    @ObservationIgnored private var timer: Timer?
    /// Off while taking test pictures, so no permission prompt covers them.
    @ObservationIgnored var notificationsEnabled = true

    var threshold: Int64 {
        Int64(max(1, UserDefaults.standard.integer(forKey: SettingsKey.lowSpaceThresholdGB))) * 1_000_000_000
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if notificationsEnabled, UserDefaults.standard.bool(forKey: SettingsKey.lowSpaceAlert) {
            requestNotificationPermission()
        }
    }

    /// Reads the disk again and alerts if free space has just run low.
    func refresh() {
        volume = VolumeInfo.startupDisk()
        let low = volume.map { $0.available < threshold } ?? false
        defer { isLow = low }
        guard low, notificationsEnabled, UserDefaults.standard.bool(forKey: SettingsKey.lowSpaceAlert),
            let volume
        else { return }
        // One alert when it becomes low, then at most one a day while it stays low.
        let last = UserDefaults.standard.double(forKey: SettingsKey.lastLowSpaceAlert)
        let now = Date().timeIntervalSince1970
        guard now - last >= 86_400 || (!isLow && now - last >= 3600) else { return }
        UserDefaults.standard.set(now, forKey: SettingsKey.lastLowSpaceAlert)

        let content = UNMutableNotificationContent()
        content.title = L("Your disk is almost full")
        let regenerable = Int64(UserDefaults.standard.double(forKey: SettingsKey.lastScanRegenerable))
        content.body = regenerable > 0
            ? L("%@ free. The last scan found %@ that can be removed at no risk.", formatBytes(volume.available), formatBytes(regenerable))
            : L("%@ free. Open DiskRescue to see what can be removed.", formatBytes(volume.available))
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}

/// Free space in as few characters as fit the menu bar: "34 GB", "8.2 GB".
func formatBytesShort(_ bytes: Int64) -> String {
    let gigabytes = Double(bytes) / 1_000_000_000
    if gigabytes >= 10 {
        return "\(Int(gigabytes.rounded())) GB"
    }
    if gigabytes >= 1 {
        return gigabytes.formatted(.number.precision(.fractionLength(1))) + " GB"
    }
    return formatBytes(bytes)
}
