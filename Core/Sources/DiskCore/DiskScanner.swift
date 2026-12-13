import Darwin
import Foundation

public struct ScanStats: Sendable {
    public var files = 0
    public var directories = 0
    public var bytes: Int64 = 0
    /// Directories or entries that could not be read.
    public var inaccessible = 0
    /// Other volumes found inside the scanned tree and left out.
    public var skippedMounts = 0
    /// Cloud-only folders left out so they are not downloaded.
    public var skippedCloud = 0
    public var duration: TimeInterval = 0
}

public struct ScanResult: Sendable {
    public let root: FileNode
    public let stats: ScanStats
}

public enum ScanError: Error, Equatable {
    case notADirectory(String)
    case cancelled
}

/// Scans a directory tree in parallel and builds a `FileNode` tree.
///
/// Sizes are allocated sizes (what the files occupy on disk). Hard links and
/// APFS clones are counted once, so a folder's size approximates what
/// removing it would release.
public final class DiskScanner: @unchecked Sendable {
    public struct Options: Sendable {
        /// Files below this size are summed into their directory instead of
        /// getting their own node.
        public var largeFileThreshold: Int64 = 1 << 20
        public var threads = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
        public init() {}
    }

    public struct Progress: Sendable {
        public struct Folder: Sendable, Identifiable {
            /// Path relative to the scanned folder.
            public let name: String
            public let bytes: Int64
            public var id: String { name }

            public init(name: String, bytes: Int64) {
                self.name = name
                self.bytes = bytes
            }
        }

        public var files = 0
        public var bytes: Int64 = 0
        public var currentPath = ""
        /// Running totals of the folders near the top of the scanned tree,
        /// largest first. A folder's total leaves out the subfolders that
        /// are listed on their own.
        public var folders: [Folder] = []
        /// The folders that take the most space so far, largest first.
        public var topFolders: [Folder] { Array(folders.prefix(8)) }

        public init(files: Int = 0, bytes: Int64 = 0, currentPath: String = "", folders: [Folder] = []) {
            self.files = files
            self.bytes = bytes
            self.currentPath = currentPath
            self.folders = folders
        }
    }

    private struct Work {
        let node: FileNode
        let path: String
        var depth = 0
        /// Index of the folder near the top that this directory counts towards.
        var group = -1
    }

    private struct LinkKey: Hashable {
        let device: Int32
        let fileID: UInt64
    }

    /// Paths never entered when scanning from the filesystem root: the data
    /// volume is already reached through the root's firmlinks, and the rest
    /// are other volumes or synthetic directories.
    private static let rootExclusions: Set<String> = [
        "/System/Volumes", "/Volumes", "/dev", "/.vol", "/.nofollow", "/.resolve",
    ]

    private let options: Options

    private let stateLock = NSLock()
    private var stats = ScanStats()
    private var currentPath = ""
    private var cancelled = false
    private var groupNames: [String] = []
    private var groupBytes: [Int64] = []
    /// Folders down to this depth get their own running total.
    private var groupDepth = 2
    private var rootPrefixLength = 0

    private let dedupeLock = NSLock()
    private var seenLinks = Set<LinkKey>()
    private var seenClones = Set<UInt64>()

    private let queueCondition = NSCondition()
    private var queue: [Work] = []
    private var activeWorkers = 0

    private var allowedDevices = Set<Int32>()
    private var exclusions = Set<String>()
    private var extended = true

    public init(options: Options = Options()) {
        self.options = options
    }

    public var progress: Progress {
        stateLock.withLock {
            let top = zip(groupNames, groupBytes)
                .filter { $0.1 > 0 }
                .sorted { $0.1 > $1.1 }
                .prefix(600)
                .map { Progress.Folder(name: $0.0, bytes: $0.1) }
            return Progress(files: stats.files, bytes: stats.bytes, currentPath: currentPath, folders: top)
        }
    }

    public func cancel() {
        stateLock.withLock { cancelled = true }
    }

    private var isCancelled: Bool {
        stateLock.withLock { cancelled }
    }

    /// Scans `rootPath`. Blocks until done; call from a background thread.
    /// A scanner instance is single use.
    public func scan(_ rootPath: String) throws -> ScanResult {
        let started = Date()
        let rootPath = rootPath.count > 1 && rootPath.hasSuffix("/") ? String(rootPath.dropLast()) : rootPath

        var info = stat()
        guard lstat(rootPath, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw ScanError.notADirectory(rootPath)
        }
        allowedDevices = [info.st_dev]
        rootPrefixLength = rootPath == "/" ? 1 : rootPath.count + 1
        if rootPath == "/" {
            groupDepth = 3
            exclusions = Self.rootExclusions
            var dataInfo = stat()
            if lstat("/System/Volumes/Data", &dataInfo) == 0 {
                allowedDevices.insert(dataInfo.st_dev)
            }
        }
        extended = BulkDirectoryReader.supportsExtendedAttributes(at: rootPath)

        let root = FileNode(name: rootPath, kind: .directory, modified: Int64(info.st_mtimespec.tv_sec), parent: nil)
        queue = [Work(node: root, path: rootPath)]

        DispatchQueue.concurrentPerform(iterations: options.threads) { _ in
            self.runWorker()
        }

        if isCancelled { throw ScanError.cancelled }
        Self.finalize(root)

        var result = stateLock.withLock { stats }
        result.bytes = root.size
        result.files = root.fileCount
        result.duration = Date().timeIntervalSince(started)
        return ScanResult(root: root, stats: result)
    }

    // MARK: - Workers

    private func runWorker() {
        let reader = BulkDirectoryReader(extended: extended)
        while true {
            queueCondition.lock()
            while queue.isEmpty && activeWorkers > 0 {
                queueCondition.wait()
            }
            guard let work = queue.popLast() else {
                queueCondition.broadcast()
                queueCondition.unlock()
                return
            }
            activeWorkers += 1
            queueCondition.unlock()

            let found = isCancelled ? [] : readDirectory(work, reader: reader)

            queueCondition.lock()
            queue.append(contentsOf: found)
            activeWorkers -= 1
            queueCondition.broadcast()
            queueCondition.unlock()
        }
    }

    private func readDirectory(_ work: Work, reader: BulkDirectoryReader) -> [Work] {
        let node = work.node
        let fd = open(work.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else {
            node.isInaccessible = true
            stateLock.withLock { stats.inaccessible += 1 }
            return []
        }
        defer { close(fd) }

        let prefix = work.path == "/" ? "/" : work.path + "/"
        var children: [FileNode] = []
        var subdirectories: [Work] = []
        let childDepth = work.depth + 1
        var looseBytes: Int64 = 0
        var looseCount = 0
        var fileCount = 0
        var bytes: Int64 = 0
        var inaccessible = 0
        var mounts = 0
        var cloud = 0

        let status = reader.forEachEntry(fd: fd) { entry in
            if entry.error != 0 {
                inaccessible += 1
                return
            }
            if entry.isDirectory {
                let name = String(cString: entry.name)
                let path = prefix + name
                if !allowedDevices.contains(entry.devID) {
                    mounts += 1
                    return
                }
                if entry.isDataless {
                    cloud += 1
                    return
                }
                if !exclusions.isEmpty && exclusions.contains(path) { return }
                let child = FileNode(name: name, kind: .directory, modified: entry.modified, parent: node)
                children.append(child)
                subdirectories.append(Work(node: child, path: path, depth: childDepth, group: work.group))
            } else if entry.isRegularFile {
                let size = countedSize(of: entry)
                fileCount += 1
                bytes += size
                if size >= options.largeFileThreshold {
                    let child = FileNode(
                        name: String(cString: entry.name), kind: .file, modified: entry.modified, parent: node,
                        isCloudOnly: entry.isDataless)
                    child.size = size
                    child.fileCount = 1
                    children.append(child)
                } else {
                    looseBytes += size
                    looseCount += 1
                }
            }
        }
        if status != 0 {
            node.isInaccessible = true
            inaccessible += 1
        }

        node.children = children
        node.looseBytes = looseBytes
        node.looseCount = looseCount

        stateLock.withLock {
            stats.files += fileCount
            stats.bytes += bytes
            stats.directories += 1
            stats.inaccessible += inaccessible
            stats.skippedMounts += mounts
            stats.skippedCloud += cloud
            currentPath = work.path
            if work.group >= 0 {
                groupBytes[work.group] += bytes
            }
            if childDepth <= groupDepth {
                for index in subdirectories.indices {
                    subdirectories[index].group = groupNames.count
                    groupNames.append(String(subdirectories[index].path.dropFirst(rootPrefixLength)))
                    groupBytes.append(0)
                }
            }
        }
        return subdirectories
    }

    /// Allocated size of a file, or zero when its blocks were already counted
    /// through another hard link or APFS clone.
    private func countedSize(of entry: RawEntry) -> Int64 {
        let size = max(0, entry.allocSize)
        guard size > 0 else { return 0 }
        let isLinked = entry.linkCount > 1
        let isCloned = entry.mayShareBlocks && entry.cloneID != 0
        guard isLinked || isCloned else { return size }
        return dedupeLock.withLock {
            if isLinked && !seenLinks.insert(LinkKey(device: entry.devID, fileID: entry.fileID)).inserted {
                return 0
            }
            if isCloned && !seenClones.insert(entry.cloneID).inserted {
                return 0
            }
            return size
        }
    }

    // MARK: - Totals

    /// Sums sizes bottom-up and sorts every directory's children by size.
    private static func finalize(_ root: FileNode) {
        var order: [FileNode] = [root]
        var index = 0
        while index < order.count {
            for child in order[index].children where child.isDirectory {
                order.append(child)
            }
            index += 1
        }
        for node in order.reversed() {
            var size = node.looseBytes
            var count = node.looseCount
            for child in node.children {
                size += child.size
                count += child.fileCount
            }
            node.size = size
            node.fileCount = count
            node.children.sort { $0.size > $1.size }
        }
    }
}

/// Capacity figures of the startup disk, used to show how much of the used
/// space a scan accounts for.
public struct VolumeInfo: Sendable {
    public let total: Int64
    public let available: Int64
    /// Everything in use on the disk: all its volumes and their snapshots.
    public var used: Int64 { total - available }

    public init(total: Int64, available: Int64) {
        self.total = total
        self.available = available
    }

    public static func startupDisk() -> VolumeInfo? {
        var info = statfs()
        guard statfs("/System/Volumes/Data", &info) == 0 || statfs("/", &info) == 0 else { return nil }
        let block = Int64(info.f_bsize)
        return VolumeInfo(total: Int64(info.f_blocks) * block, available: Int64(info.f_bavail) * block)
    }
}
