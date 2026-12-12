import Foundation

/// How risky it is to remove an item.
public enum SafetyLevel: Sendable {
    /// Regenerated automatically (caches, logs, build output, the Trash).
    case safe
    /// Belongs to the user or to an app; removing it loses something.
    case review
    /// Part of macOS or a folder the system relies on. Never removed.
    case protected
}

public enum SafetyReason: String, Sendable {
    case cache
    case logs
    case trash
    case buildArtifacts
    case dependencies
    case installer
    case application
    case appData
    case userData
    case other
    case system
    case essentialFolder
}

public struct SafetyVerdict: Sendable, Equatable {
    public let level: SafetyLevel
    public let reason: SafetyReason
}

/// Classifies a path by how safe it is to remove. Rules are deliberately
/// conservative: anything not known to be regenerable needs a review.
public struct SafetyClassifier: Sendable {
    public let home: String
    private let essentials: Set<String>
    private let safeRoots: [(prefix: String, reason: SafetyReason)]

    private static let systemPrefixes = ["/System", "/usr", "/bin", "/sbin", "/private", "/Library/Apple", "/cores"]
    public static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "exe", "msi", "xip"]
    /// Folder names apps use for disposable data inside their own support
    /// folder or container (mostly Chromium and Electron conventions).
    public static let cacheFolderNames: Set<String> = [
        "Cache", "Caches", "Code Cache", "GPUCache", "CachedData", "CachedExtensionVSIXs", "ShaderCache",
        "GrShaderCache", "GraphiteDawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "DawnCache",
    ]

    public init(home: String = NSHomeDirectory()) {
        self.home = home
        var essentials: Set<String> = [
            "/", "/Users", "/Users/Shared", "/Applications", "/Library", "/opt", "/opt/homebrew",
            "/usr/local", home,
        ]
        for folder in ["Library", "Documents", "Desktop", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications"] {
            essentials.insert(home + "/" + folder)
        }
        for folder in [
            "Application Support", "Caches", "Containers", "Group Containers", "Preferences", "Developer",
            "Mobile Documents", "CloudStorage", "Mail", "Messages", "Keychains", "Logs",
        ] {
            essentials.insert(home + "/Library/" + folder)
        }
        self.essentials = essentials
        self.safeRoots = [
            (home + "/Library/Caches", .cache),
            (home + "/.cache", .cache),
            (home + "/.npm/_cacache", .cache),
            (home + "/.gradle/caches", .cache),
            (home + "/.cargo/registry/cache", .cache),
            (home + "/.platformio/.cache", .cache),
            ("/Library/Caches", .cache),
            (home + "/Library/Developer/Xcode/DerivedData", .buildArtifacts),
            (home + "/Library/Developer/Xcode/iOS DeviceSupport", .buildArtifacts),
            (home + "/Library/Developer/CoreSimulator/Caches", .cache),
            (home + "/Library/Logs", .logs),
            ("/Library/Logs", .logs),
            (home + "/.Trash", .trash),
        ]
    }

    public func classify(_ path: String) -> SafetyVerdict {
        if essentials.contains(path) {
            return SafetyVerdict(level: .protected, reason: .essentialFolder)
        }
        if !Self.isInside(path, "/usr/local") {
            for prefix in Self.systemPrefixes where Self.isInside(path, prefix) {
                return SafetyVerdict(level: .protected, reason: .system)
            }
        }
        for root in safeRoots where Self.isInside(path, root.prefix) {
            return SafetyVerdict(level: .safe, reason: root.reason)
        }

        let components = path.split(separator: "/")
        for library in ["Application Support", "Containers", "Group Containers"] {
            let base = home + "/Library/" + library
            guard Self.isInside(path, base) else { continue }
            let inside = path.dropFirst(base.count).split(separator: "/")
            if inside.contains(where: { Self.cacheFolderNames.contains(String($0)) }) {
                return SafetyVerdict(level: .safe, reason: .cache)
            }
        }
        if components.contains("node_modules") || components.contains("Pods") {
            return SafetyVerdict(level: .review, reason: .dependencies)
        }
        let fileExtension = (components.last?.split(separator: ".").last).map { $0.lowercased() } ?? ""
        if Self.isInside(path, home + "/Downloads"), Self.installerExtensions.contains(fileExtension) {
            return SafetyVerdict(level: .review, reason: .installer)
        }
        if Self.isInside(path, "/Applications") || Self.isInside(path, home + "/Applications") {
            return SafetyVerdict(level: .review, reason: .application)
        }
        if Self.isInside(path, home + "/Library") {
            return SafetyVerdict(level: .review, reason: .appData)
        }
        if Self.isInside(path, home) {
            return SafetyVerdict(level: .review, reason: .userData)
        }
        return SafetyVerdict(level: .review, reason: .other)
    }

    /// True when `path` is one of the essential folders or contains one, so
    /// removing it would take an essential folder with it.
    public func containsEssential(_ path: String) -> Bool {
        if essentials.contains(path) { return true }
        let prefix = path == "/" ? "/" : path + "/"
        return essentials.contains { $0.hasPrefix(prefix) }
    }

    static func isInside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }
}
