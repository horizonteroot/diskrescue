import CoreServices
import Foundation

public struct InstalledApp: Identifiable, Sendable, Hashable {
    public let path: String
    public let name: String
    public let bundleID: String
    public let version: String
    /// Size from the scan; 0 when the scan did not cover the app.
    public let size: Int64
    public let lastUsed: Date?

    public var id: String { path }
}

/// A file or folder an app left outside its bundle.
public struct AppLeftover: Identifiable, Sendable, Hashable {
    public let path: String
    /// The Library folder it was found in, such as "Caches".
    public let location: String
    public let size: Int64

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

/// Installed applications and the data they keep in the Library.
public struct AppCatalog: Sendable {
    private let home: String
    private let applicationFolders: [String]

    private static let leftoverFolders = [
        "Application Support", "Caches", "Preferences", "Preferences/ByHost", "Containers", "Group Containers",
        "Saved Application State", "HTTPStorages", "WebKit", "Logs", "Application Scripts", "Cookies", "LaunchAgents",
    ]
    /// Folders where apps commonly use their display name instead of their identifier.
    private static let nameMatchedFolders: Set<String> = ["Application Support", "Caches", "Logs"]
    private static let entrySuffixes = [".plist", ".savedState", ".binarycookies"]
    private static let topLevelDomains: Set<String> = [
        "com", "org", "net", "io", "app", "dev", "me", "co", "ai", "tv", "xyz", "eu", "de", "uk", "fr", "es",
        "it", "us", "ch", "nl", "se", "jp", "cn", "ru", "pl", "au", "ca", "at", "be", "dk", "fi", "no",
    ]

    public init(home: String = NSHomeDirectory(), applicationFolders: [String]? = nil) {
        self.home = home
        self.applicationFolders = applicationFolders ?? ["/Applications", home + "/Applications"]
    }

    // MARK: - Installed apps

    /// Apps the user can remove: those in the Applications folders, one
    /// level of subfolders included, except the ones that ship with macOS.
    public func apps(in root: FileNode?) -> [InstalledApp] {
        var apps: [InstalledApp] = []
        for folder in applicationFolders {
            for entry in Self.list(folder) {
                let path = folder + "/" + entry
                if entry.hasSuffix(".app") {
                    if let app = app(at: path, root: root) { apps.append(app) }
                } else if !entry.contains(".") {
                    for inner in Self.list(path) where inner.hasSuffix(".app") {
                        if let app = app(at: path + "/" + inner, root: root) { apps.append(app) }
                    }
                }
            }
        }
        return apps.sorted { $0.size > $1.size }
    }

    private func app(at path: String, root: FileNode?) -> InstalledApp? {
        // Apps that ship with macOS live on the sealed system volume.
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard !resolved.hasPrefix("/System/"),
            let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
            let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty
        else { return nil }
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? fileName
        var lastUsed: Date?
        if let item = MDItemCreate(kCFAllocatorDefault, path as CFString) {
            lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        }
        return InstalledApp(
            path: path, name: name.isEmpty ? fileName : name, bundleID: bundleID,
            version: (info["CFBundleShortVersionString"] as? String) ?? "",
            size: root?.descendant(atPath: path)?.size ?? 0, lastUsed: lastUsed)
    }

    /// Bundle identifiers of every application Spotlight knows about,
    /// helpers nested inside other apps included. Nil when Spotlight cannot
    /// answer, in which case nothing should be treated as orphaned.
    public static func spotlightBundleIDs() -> Set<String>? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["kMDItemContentTypeTree == 'com.apple.application-bundle'"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let output = String(data: data, encoding: .utf8) else { return nil }
        var identifiers = Set<String>()
        for path in output.split(separator: "\n") {
            if let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
                let identifier = info["CFBundleIdentifier"] as? String
            {
                identifiers.insert(identifier)
            }
        }
        // A handful of results means the index is off or still building.
        return identifiers.count >= 20 ? identifiers : nil
    }

    // MARK: - Leftovers

    /// Files and folders in the Library that belong to `app`. Matching is by
    /// exact bundle identifier or exact app name only; entries that belong
    /// to another installed app with a longer identifier are left alone.
    public func leftovers(for app: InstalledApp, otherBundleIDs: [String], root: FileNode?) -> [AppLeftover] {
        let identifier = app.bundleID.lowercased()
        let name = app.name.lowercased()
        let others = otherBundleIDs.map { $0.lowercased() }.filter { $0 != identifier && $0.hasPrefix(identifier + ".") }
        var found: [AppLeftover] = []

        for folder in Self.leftoverFolders {
            let base = home + "/Library/" + folder
            for entry in Self.list(base) {
                var stem = entry.lowercased()
                for suffix in Self.entrySuffixes where stem.hasSuffix(suffix.lowercased()) {
                    stem = String(stem.dropLast(suffix.count))
                }
                var matches = stem == identifier || stem.hasPrefix(identifier + ".")
                if matches, others.contains(where: { stem == $0 || stem.hasPrefix($0 + ".") }) {
                    matches = false
                }
                if !matches, folder == "Group Containers" || folder == "Application Scripts" {
                    matches = stem.hasSuffix("." + identifier)
                }
                if !matches, Self.nameMatchedFolders.contains(folder), name.count >= 3 {
                    matches = stem == name
                }
                guard matches else { continue }
                let path = base + "/" + entry
                found.append(AppLeftover(path: path, location: folder, size: Self.size(of: path, root: root)))
            }
        }
        return found.sorted { $0.size > $1.size }
    }

    private static func size(of path: String, root: FileNode?) -> Int64 {
        if let node = root?.descendant(atPath: path) { return node.size }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return 0 }
        return Int64(info.st_blocks) * 512
    }

    private static func list(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
    }

    // MARK: - Orphans

    /// The bundle identifier a Library entry is named after, lowercased, or
    /// nil when the name does not look like one.
    public static func bundleIdentifier(fromEntryName name: String) -> String? {
        var stem = name
        for suffix in entrySuffixes where stem.hasSuffix(suffix) {
            stem = String(stem.dropLast(suffix.count))
        }
        var parts = stem.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.first == "group" { parts.removeFirst() }
        // Team identifier prefix, as in "ABCDE12345.com.example.app".
        if let first = parts.first, first.count == 10, first == first.uppercased(),
            first.allSatisfy({ $0.isLetter || $0.isNumber })
        {
            parts.removeFirst()
        }
        guard parts.count >= 3, topLevelDomains.contains(parts[0].lowercased()),
            parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } })
        else { return nil }
        return parts.joined(separator: ".").lowercased()
    }

    /// Whether no installed app could own `identifier`. Conservative: any
    /// installed app from the same vendor keeps the entry.
    public static func isOrphan(_ identifier: String, installed: Set<String>) -> Bool {
        if identifier.hasPrefix("com.apple.") { return false }
        let vendor = identifier.split(separator: ".").prefix(2).joined(separator: ".") + "."
        return !installed.contains { $0 == identifier || $0.hasPrefix(vendor) }
    }
}
