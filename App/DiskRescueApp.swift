import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// With the menu bar item on, the app stays to watch the free space.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !UserDefaults.standard.bool(forKey: SettingsKey.showMenuBarIcon)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opened by macOS at login: stay in the menu bar without a window.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        guard atLogin, UserDefaults.standard.bool(forKey: SettingsKey.showMenuBarIcon) else { return }
        DispatchQueue.main.async {
            for window in NSApp.windows where window.identifier?.rawValue.hasPrefix("main") == true {
                window.close()
            }
        }
    }
}

@main
struct DiskRescueApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var monitor = DiskMonitor()
    @AppStorage(SettingsKey.showMenuBarIcon) private var showMenuBarIcon = true

    init() {
        UserDefaults.standard.register(defaults: SettingsKey.defaults)
    }

    var body: some Scene {
        Window("DiskRescue", id: "main") {
            Group {
                if CommandLine.arguments.contains("--preview-menu") {
                    // Testing aid: the menu bar panel and the settings, in
                    // the window so `--snapshot` can take a picture of them.
                    HStack(alignment: .top, spacing: 30) {
                        MenuBarPanel()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        SettingsView()
                    }
                    .padding(30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
                } else {
                    ContentView()
                }
            }
                .environment(model)
                .environment(monitor)
                .frame(minWidth: 980, minHeight: 620)
                .task {
                    monitor.notificationsEnabled = !CommandLine.arguments.contains("--snapshot")
                    monitor.start()
                    // Testing aids: `--scan <path>` starts a scan at launch
                    // (`--demo` shows a made-up disk instead) and
                    // `--snapshot <file.png>` saves a picture of the window once
                    // the scan is done, of the tab named by `--mode` (and `--documents`
                    // or `--downloads` for the Folders tab).
                    let arguments = CommandLine.arguments
                    if let flag = arguments.firstIndex(of: "--scan"), flag + 1 < arguments.count {
                        model.scan(arguments[flag + 1])
                    }
                    if arguments.contains("--demo") {
                        model.loadDemo()
                    }
                    if let flag = arguments.firstIndex(of: "--window-height"), flag + 1 < arguments.count,
                        let height = Double(arguments[flag + 1]),
                        let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" })
                    {
                        // A taller window, to fit a whole page in one picture.
                        window.setContentSize(NSSize(width: window.frame.width, height: height))
                    }
                    if let flag = arguments.firstIndex(of: "--snapshot"), flag + 1 < arguments.count {
                        if let at = arguments.firstIndex(of: "--during"), at + 1 < arguments.count {
                            // Picture of the welcome or scanning screen instead.
                            try? await Task.sleep(for: .seconds(Double(arguments[at + 1]) ?? 2))
                            saveWindowSnapshot(to: arguments[flag + 1])
                            return
                        }
                        while model.phase != .ready {
                            try? await Task.sleep(for: .milliseconds(200))
                        }
                        if let flag = arguments.firstIndex(of: "--mode"), flag + 1 < arguments.count {
                            let modes: [String: AppModel.Mode] = [
                                "map": .map, "cleanup": .cleanup, "folders": .folders, "apps": .apps,
                                "large": .largeFiles, "duplicates": .duplicates,
                            ]
                            model.mode = modes[arguments[flag + 1]] ?? .overview
                            if let folder = UserFolder.allCases.first(where: { arguments.contains("--" + $0.rawValue) }) {
                                model.userFolder = folder
                            }
                            try? await Task.sleep(for: .seconds(4))
                        }
                        try? await Task.sleep(for: .seconds(1))
                        saveWindowSnapshot(to: arguments[flag + 1])
                    }
                }
        }
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Scan") {
                Button("Scan Whole Disk") { model.scan("/") }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Scan Home Folder") { model.scan(NSHomeDirectory()) }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Choose Folder…") { model.chooseFolderAndScan() }
                    .keyboardShortcut("o")
                Divider()
                Button("Rescan") { model.rescan() }
                    .keyboardShortcut("r")
                    .disabled(model.phase != .ready)
                Divider()
                Button("Enclosing Folder") { model.goUp() }
                    .keyboardShortcut(.upArrow)
                    .disabled(model.phase != .ready)
                Button("Add Selection to Basket") {
                    if let node = model.selection { model.toggleBasket(node) }
                }
                .keyboardShortcut(.delete)
                .disabled(model.selection == nil)
            }
        }

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarPanel()
                .environment(model)
                .environment(monitor)
        } label: {
            MenuBarLabel()
                .environment(monitor)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(monitor)
        }
    }
}

@MainActor
private func saveWindowSnapshot(to path: String) {
    guard let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}
