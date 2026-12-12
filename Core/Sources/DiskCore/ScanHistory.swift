import CryptoKit
import Foundation

/// The sizes of the larger folders and files of a scan, kept on disk so the
/// next scan can tell what grew and what shrank.
public struct ScanSnapshot: Codable, Sendable, Equatable {
    public var date: Date
    public var rootPath: String
    /// Size of everything the scan could read.
    public var totalBytes: Int64
    /// Free space on the startup disk when the scan ended.
    public var freeBytes: Int64?
    /// Whether the scan could read the folders macOS protects.
    public var fullDiskAccess: Bool
    /// Items smaller than this were left out.
    public var minimumSize: Int64
    /// Absolute path to size on disk.
    public var sizes: [String: Int64]

    public init(
        date: Date, rootPath: String, totalBytes: Int64, freeBytes: Int64?, fullDiskAccess: Bool,
        minimumSize: Int64, sizes: [String: Int64]
    ) {
        self.date = date
        self.rootPath = rootPath
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.fullDiskAccess = fullDiskAccess
        self.minimumSize = minimumSize
        self.sizes = sizes
    }

    /// Records every item of at least `minimumSize`, down to `maxDepth`
    /// levels below the root. Packages (apps, libraries) count as one item.
    public static func capture(
        root: FileNode, date: Date = Date(), freeBytes: Int64? = nil, fullDiskAccess: Bool = true,
        minimumSize: Int64 = 50 << 20, maxDepth: Int = 7
    ) -> ScanSnapshot {
        var sizes: [String: Int64] = [:]
        func visit(_ node: FileNode, path: String, depth: Int) {
            sizes[path] = node.size
            guard node.isDirectory, !node.isPackage, depth < maxDepth else { return }
            for child in node.children where child.size >= minimumSize {
                visit(child, path: path == "/" ? "/" + child.name : path + "/" + child.name, depth: depth + 1)
            }
        }
        let rootPath = root.path
        visit(root, path: rootPath, depth: 0)
        return ScanSnapshot(
            date: date, rootPath: rootPath, totalBytes: root.size, freeBytes: freeBytes,
            fullDiskAccess: fullDiskAccess, minimumSize: minimumSize, sizes: sizes)
    }
}

/// One folder or file whose size differs between two scans.
public struct ScanChange: Identifiable, Sendable, Equatable {
    public let path: String
    /// Size in the earlier scan; nil when it was not recorded, which means
    /// it did not exist or was under the snapshot's minimum size.
    public let before: Int64?
    /// Size now; nil when it is gone or fell under the minimum size.
    public let after: Int64?

    public var id: String { path }
    public var delta: Int64 { (after ?? 0) - (before ?? 0) }
    public var name: String { (path as NSString).lastPathComponent }
}

/// What changed between an earlier scan and a later one of the same folder.
public struct ScanComparison: Sendable, Equatable {
    public let previousDate: Date
    public let currentDate: Date
    public let totalDelta: Int64
    /// Change in free disk space, when both scans recorded it.
    public let freeDelta: Int64?
    /// The earlier scan could not read protected folders and this one can
    /// (or the other way round), so part of the difference is not real.
    public let accessChanged: Bool
    /// The most specific places that changed, largest change first.
    public let changes: [ScanChange]

    /// - Parameters:
    ///   - minimumDelta: smaller changes are ignored.
    ///   - limit: at most this many changes are returned.
    public init?(previous: ScanSnapshot, current: ScanSnapshot, minimumDelta: Int64 = 100 << 20, limit: Int = 12) {
        guard previous.rootPath == current.rootPath else { return nil }
        previousDate = previous.date
        currentDate = current.date
        totalDelta = current.totalBytes - previous.totalBytes
        if let before = previous.freeBytes, let after = current.freeBytes {
            freeDelta = after - before
        } else {
            freeDelta = nil
        }
        accessChanged = previous.fullDiskAccess != current.fullDiskAccess

        // Everything that moved by at least the minimum, the root aside:
        // its change is the total.
        var candidates: [String: ScanChange] = [:]
        for path in Set(previous.sizes.keys).union(current.sizes.keys) where path != current.rootPath {
            let change = ScanChange(path: path, before: previous.sizes[path], after: current.sizes[path])
            if abs(change.delta) >= minimumDelta {
                candidates[path] = change
            }
        }
        // A folder whose change is explained by the items inside it is
        // dropped, so the list points at the deepest place responsible.
        var explained: [String: Int64] = [:]
        for (path, change) in candidates {
            let parent = (path as NSString).deletingLastPathComponent
            if candidates[parent] != nil {
                explained[parent, default: 0] += abs(change.delta)
            }
        }
        let specific = candidates.values.filter { change in
            Double(explained[change.path] ?? 0) < 0.7 * Double(abs(change.delta))
        }
        changes = Array(
            specific.sorted {
                abs($0.delta) != abs($1.delta) ? abs($0.delta) > abs($1.delta) : $0.path < $1.path
            }.prefix(limit))
    }
}

/// Keeps the snapshots of past scans as JSON files in one directory.
public struct ScanHistoryStore: Sendable {
    public struct Entry: Identifiable, Sendable, Equatable {
        public let url: URL
        public let date: Date
        public var id: URL { url }
    }

    public let directory: URL
    /// The newest snapshots are all kept; older ones are thinned to one a day.
    public var keepRecent = 3
    public var keepTotal = 30

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Application Support/DiskRescue/History`.
    public static func standard() -> ScanHistoryStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return ScanHistoryStore(directory: base.appendingPathComponent("DiskRescue/History", isDirectory: true))
    }

    /// Snapshots of scans of the given folder, newest first.
    public func entries(forRoot rootPath: String) -> [Entry] {
        let prefix = Self.key(for: rootPath) + "-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> Entry? in
            guard name.hasPrefix(prefix), name.hasSuffix(".json"),
                let seconds = TimeInterval(name.dropFirst(prefix.count).dropLast(5))
            else { return nil }
            return Entry(url: directory.appendingPathComponent(name), date: Date(timeIntervalSince1970: seconds))
        }
        .sorted { $0.date > $1.date }
    }

    public func load(_ entry: Entry) -> ScanSnapshot? {
        guard let data = try? Data(contentsOf: entry.url) else { return nil }
        return try? JSONDecoder().decode(ScanSnapshot.self, from: data)
    }

    /// Writes the snapshot and thins out the older ones of the same folder.
    @discardableResult
    public func save(_ snapshot: ScanSnapshot) throws -> Entry {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let seconds = Int(snapshot.date.timeIntervalSince1970)
        let url = directory.appendingPathComponent("\(Self.key(for: snapshot.rootPath))-\(seconds).json")
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        prune(rootPath: snapshot.rootPath)
        return Entry(url: url, date: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    private func prune(rootPath: String) {
        let all = entries(forRoot: rootPath)
        var kept = 0
        var days = Set<Int>()
        for (index, entry) in all.enumerated() {
            let day = Int(entry.date.timeIntervalSince1970 / 86_400)
            if index < keepRecent || (kept < keepTotal && !days.contains(day)) {
                kept += 1
                days.insert(day)
            } else {
                try? FileManager.default.removeItem(at: entry.url)
            }
        }
    }

    /// File name prefix that identifies the scanned folder.
    static func key(for rootPath: String) -> String {
        SHA256.hash(data: Data(rootPath.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}
