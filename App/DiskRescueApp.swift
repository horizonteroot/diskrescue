import AppKit
import SwiftUI

@main
struct DiskRescueApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("DiskRescue", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 980, minHeight: 620)
                .task {
                    // Testing aids: `--scan <path>` starts a scan at launch and
                    // `--snapshot <file.png>` saves a picture of the window once
                    // the scan is done (of the Cleanup tab with `--cleanup`).
                    let arguments = CommandLine.arguments
                    if let flag = arguments.firstIndex(of: "--scan"), flag + 1 < arguments.count {
                        model.scan(arguments[flag + 1])
                    }
                    if let flag = arguments.firstIndex(of: "--snapshot"), flag + 1 < arguments.count {
                        while model.phase != .ready {
                            try? await Task.sleep(for: .milliseconds(200))
                        }
                        if arguments.contains("--cleanup") { model.mode = .cleanup }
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
