import Foundation

/// One thing the cleanup can move to the Trash.
public struct CleanupItem: Identifiable, Sendable {
    public let node: FileNode
    public let path: String
    public let title: String
    /// The app that owns it seems to be running; cleaning it now may confuse
    /// the app, so it is not selected by default.
    public let inUse: Bool

    public var id: String { path }
    public var size: Int64 { node.size }
}

public struct CleanupGroup: Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case userCaches
        case appCaches
        case developerCaches
        case xcode
        case logs
        case installers
    }

    public let kind: Kind
    public let items: [CleanupItem]

    public var id: Kind { kind }
    public var size: Int64 { items.reduce(0) { $0 + $1.size } }
    /// Everything in the group is regenerated automatically. Installers are
    /// not: they are offered, never preselected.
    public var isRegenerable: Bool { kind != .installers }
}

/// Finds what can be cleaned in an already scanned tree. It only reads the
/// tree, so it is instant and never touches the disk.
public struct CleanupFinder: Sendable {
    private let home: String
    private let running: Set<String>
    private let minimumSize: Int64

    /// Caches inside ~/Library/Caches that belong to developer tools.
    private static let developerCacheNames: Set<String> = [
        "Homebrew", "Yarn", "pip", "pipenv", "pypoetry", "CocoaPods", "org.swift.swiftpm", "go-build",
        "ms-playwright", "node-gyp", "electron", "electron-builder", "typescript", "pnpm", "esphome",
        "deno", "bun", "Cypress", "puppeteer",
    ]

    /// - Parameter runningApps: bundle identifiers and names of running apps.
    public init(home: String = NSHomeDirectory(), runningApps: Set<String> = [], minimumSize: Int64 = 1 << 20) {
        self.home = home
        self.running = Set(runningApps.map { $0.lowercased() })
        self.minimumSize = minimumSize
    }

    public func find(in root: FileNode) -> [CleanupGroup] {
        var groups: [CleanupGroup.Kind: [CleanupItem]] = [:]
        func add(_ kind: CleanupGroup.Kind, _ node: FileNode, title: String? = nil, inUse: Bool = false) {
            guard node.size >= minimumSize else { return }
            groups[kind, default: []].append(
                CleanupItem(node: node, path: node.path, title: title ?? node.name, inUse: inUse))
        }
        func children(_ relative: String) -> [FileNode] {
            root.descendant(atPath: home + "/" + relative)?.children ?? []
        }
        func isRunning(_ names: String...) -> Bool {
            names.contains { running.contains($0.lowercased()) }
        }

        for cache in children("Library/Caches") {
            if Self.developerCacheNames.contains(cache.name) {
                add(.developerCaches, cache)
            } else if !cache.name.hasPrefix("com.apple.") {
                add(.userCaches, cache, inUse: isRunning(cache.name))
            }
        }

        for cache in children(".cache") {
            add(.developerCaches, cache)
        }
        for relative in [".npm/_cacache", ".gradle/caches", ".cargo/registry/cache", ".platformio/.cache", ".bun/install/cache"] {
            if let node = root.descendant(atPath: home + "/" + relative) {
                add(.developerCaches, node, title: relative)
            }
        }

        let xcodeRunning = isRunning("com.apple.dt.Xcode")
        for relative in ["DerivedData", "iOS DeviceSupport", "watchOS DeviceSupport", "tvOS DeviceSupport"] {
            for node in children("Library/Developer/Xcode/" + relative) {
                add(.xcode, node, title: relative + " › " + node.name, inUse: xcodeRunning)
            }
        }
        if let node = root.descendant(atPath: home + "/Library/Developer/CoreSimulator/Caches") {
            add(.xcode, node, title: "CoreSimulator › Caches", inUse: xcodeRunning)
        }

        // Cache folders that apps keep inside their own support folder.
        for app in children("Library/Application Support") where app.isDirectory {
            var level = [(node: app, trail: [app.name])]
            for _ in 0..<3 {
                var next: [(node: FileNode, trail: [String])] = []
                for (node, trail) in level {
                    for child in node.children where child.isDirectory {
                        let childTrail = trail + [child.name]
                        if SafetyClassifier.cacheFolderNames.contains(child.name) {
                            let second = trail.count > 1 ? trail[1] : ""
                            add(
                                .appCaches, child, title: childTrail.joined(separator: " › "),
                                inUse: isRunning(app.name, second, app.name + " " + second))
                        } else {
                            next.append((child, childTrail))
                        }
                    }
                }
                level = next
            }
        }
        for container in children("Library/Containers") {
            if let node = container.descendant(atPath: container.path + "/Data/Library/Caches") {
                add(.appCaches, node, title: container.name + " › Caches", inUse: isRunning(container.name))
            }
        }

        for log in children("Library/Logs") {
            add(.logs, log)
        }

        for file in children("Downloads") where !file.isDirectory || file.isPackage {
            let fileExtension = (file.name as NSString).pathExtension.lowercased()
            if SafetyClassifier.installerExtensions.contains(fileExtension) {
                add(.installers, file)
            }
        }

        return CleanupGroup.Kind.allCases.compactMap { kind in
            guard let items = groups[kind], !items.isEmpty else { return nil }
            return CleanupGroup(kind: kind, items: items.sorted { $0.size > $1.size })
        }
    }
}
