import CryptoKit
import Darwin
import Foundation

/// Files with identical content.
public struct DuplicateGroup: Identifiable, Sendable {
    public let id: Int
    /// Size of each copy in bytes.
    public let fileSize: Int64
    /// The copies, the one with the shortest path first.
    public var files: [FileNode]

    /// Space the extra copies take.
    public var wasted: Int64 { files.dropFirst().reduce(0) { $0 + $1.size } }
}

/// Finds duplicate files of 1 MB or more among the user's data by comparing
/// sizes, then a quick sample of each file, then a full SHA-256.
public final class DuplicateFinder: @unchecked Sendable {
    public struct Progress: Sendable {
        public var hashedBytes: Int64 = 0
        public var totalBytes: Int64 = 0
        public var fraction: Double { totalBytes > 0 ? min(1, Double(hashedBytes) / Double(totalBytes)) : 0 }
    }

    private struct Candidate {
        let node: FileNode
        let path: String
        let size: Int64
    }

    private let classifier: SafetyClassifier
    private let lock = NSLock()
    private var state = Progress()
    private var cancelled = false

    private static let sampleSize = 64 * 1024
    private static let chunkSize = 1 << 20

    public init(classifier: SafetyClassifier) {
        self.classifier = classifier
    }

    public var progress: Progress { lock.withLock { state } }

    public func cancel() {
        lock.withLock { cancelled = true }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// Blocks until done; call from a background thread. Returns groups
    /// sorted by wasted space, or an empty list when cancelled.
    public func find(in root: FileNode) -> [DuplicateGroup] {
        var bySize: [Int64: [Candidate]] = [:]
        var seenFiles = Set<UInt64>()
        LargeFileFinder.searchRoot(in: root, home: classifier.home).forEachFile { node in
            let path = node.path
            guard classifier.classify(path).level == .review else { return }
            var info = stat()
            // Regular files only, and never cloud placeholders: reading one
            // would download it.
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                info.st_flags & UInt32(SF_DATALESS) == 0, info.st_size >= 1 << 20,
                seenFiles.insert(UInt64(info.st_ino)).inserted
            else { return }
            bySize[Int64(info.st_size), default: []].append(Candidate(node: node, path: path, size: Int64(info.st_size)))
        }

        var groups = bySize.values.filter { $0.count > 1 }
        groups = regroup(groups, weight: { _ in Int64(3 * Self.sampleSize) }) { Self.digest(of: $0.path, size: $0.size, sampleOnly: true, onRead: $1) }
        groups = regroup(groups, weight: { $0.size }) { Self.digest(of: $0.path, size: $0.size, sampleOnly: false, onRead: $1) }
        if isCancelled { return [] }

        return groups
            .map { group in
                group.sorted { ($0.path.count, $0.path) < ($1.path.count, $1.path) }
            }
            .sorted { lhs, rhs in
                lhs.dropFirst().reduce(0) { $0 + $1.node.size } > rhs.dropFirst().reduce(0) { $0 + $1.node.size }
            }
            .enumerated()
            .map { DuplicateGroup(id: $0.offset, fileSize: $0.element[0].size, files: $0.element.map(\.node)) }
    }

    /// Splits each group by digest, hashing files in parallel.
    private func regroup(
        _ groups: [[Candidate]], weight: (Candidate) -> Int64,
        digest: @escaping @Sendable (Candidate, (Int) -> Void) -> Data?
    ) -> [[Candidate]] {
        let files = groups.enumerated().flatMap { index, group in group.map { (group: index, file: $0) } }
        lock.withLock {
            state = Progress(hashedBytes: 0, totalBytes: files.reduce(0) { $0 + weight($1.file) })
        }
        let results = UnsafeMutableBufferPointer<Data?>.allocate(capacity: files.count)
        results.initialize(repeating: nil)
        defer {
            results.deinitialize()
            results.deallocate()
        }
        let work = files
        DispatchQueue.concurrentPerform(iterations: work.count) { index in
            guard !self.isCancelled else { return }
            results[index] = digest(work[index].file) { read in
                self.lock.withLock { self.state.hashedBytes += Int64(read) }
            }
        }

        var split: [String: [Candidate]] = [:]
        for (index, entry) in files.enumerated() {
            guard let data = results[index] else { continue }
            split["\(entry.group):" + data.base64EncodedString(), default: []].append(entry.file)
        }
        return split.values.filter { $0.count > 1 }
    }

    /// SHA-256 of the whole file, or of three samples (start, middle, end).
    private static func digest(of path: String, size: Int64, sampleOnly: Bool, onRead: (Int) -> Void) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)

        var hasher = SHA256()
        let capacity = sampleOnly ? sampleSize : chunkSize
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }

        if sampleOnly {
            for offset in [0, max(0, size / 2 - Int64(sampleSize / 2)), max(0, size - Int64(sampleSize))] {
                let count = pread(fd, buffer, capacity, offset)
                guard count >= 0 else { return nil }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
                onRead(count)
            }
        } else {
            while true {
                let count = read(fd, buffer, capacity)
                if count == 0 { break }
                guard count > 0 else { return nil }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: count))
                onRead(count)
            }
        }
        return Data(hasher.finalize())
    }
}

/// Replaces a duplicate with an APFS clone of the original: both files stay
/// where they are with the same content, but share their storage.
public enum Deduplicator {
    public enum CloneError: Error, Equatable {
        case notRegularFile
        case differentVolumes
        case sameFile
        case hardLinked
        case compressed
        case contentDiffers
        case failed(Int32)
    }

    public static func replaceWithClone(original: String, duplicate: String) throws {
        var source = stat()
        var target = stat()
        guard lstat(original, &source) == 0, lstat(duplicate, &target) == 0,
            source.st_mode & S_IFMT == S_IFREG, target.st_mode & S_IFMT == S_IFREG
        else { throw CloneError.notRegularFile }
        guard source.st_dev == target.st_dev else { throw CloneError.differentVolumes }
        guard source.st_ino != target.st_ino else { throw CloneError.sameFile }
        // Replacing a hard-linked file would break its other names.
        guard target.st_nlink == 1 else { throw CloneError.hardLinked }
        // Transparently compressed files keep their data in metadata that
        // must not be mixed between files.
        guard (source.st_flags | target.st_flags) & UInt32(UF_COMPRESSED) == 0 else { throw CloneError.compressed }
        guard source.st_size == target.st_size, contentsEqual(original, duplicate) else {
            throw CloneError.contentDiffers
        }

        let folder = (duplicate as NSString).deletingLastPathComponent
        let temporary = folder + "/.diskrescue-clone-" + UUID().uuidString
        guard clonefile(original, temporary, UInt32(CLONE_NOFOLLOW)) == 0 else { throw CloneError.failed(errno) }

        // The clone starts with the original's metadata; give it the
        // duplicate's own (dates, permissions, attributes) before swapping.
        var succeeded = false
        defer { if !succeeded { unlink(temporary) } }
        removeExtendedAttributes(of: temporary)
        guard copyfile(duplicate, temporary, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw CloneError.failed(errno)
        }
        // The duplicate must not have changed while it was being compared.
        var current = stat()
        guard lstat(duplicate, &current) == 0, current.st_ino == target.st_ino,
            current.st_size == target.st_size,
            current.st_mtimespec.tv_sec == target.st_mtimespec.tv_sec,
            current.st_mtimespec.tv_nsec == target.st_mtimespec.tv_nsec
        else { throw CloneError.contentDiffers }
        guard rename(temporary, duplicate) == 0 else { throw CloneError.failed(errno) }
        succeeded = true
    }

    static func contentsEqual(_ first: String, _ second: String) -> Bool {
        let a = open(first, O_RDONLY | O_NOFOLLOW)
        let b = open(second, O_RDONLY | O_NOFOLLOW)
        defer {
            if a >= 0 { close(a) }
            if b >= 0 { close(b) }
        }
        guard a >= 0, b >= 0 else { return false }
        let size = 1 << 20
        let bufferA = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        let bufferB = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer {
            bufferA.deallocate()
            bufferB.deallocate()
        }
        while true {
            let countA = read(a, bufferA, size)
            guard countA >= 0 else { return false }
            var countB = 0
            while countB < countA {
                let more = read(b, bufferB + countB, countA - countB)
                guard more > 0 else { return false }
                countB += more
            }
            if countA == 0 { return read(b, bufferB, 1) == 0 }
            if memcmp(bufferA, bufferB, countA) != 0 { return false }
        }
    }

    private static func removeExtendedAttributes(of path: String) {
        let length = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard length > 0 else { return }
        var names = [CChar](repeating: 0, count: length)
        guard listxattr(path, &names, length, XATTR_NOFOLLOW) > 0 else { return }
        names.withUnsafeBufferPointer { buffer in
            var offset = 0
            while offset < length, let base = buffer.baseAddress {
                let name = base + offset
                removexattr(path, name, XATTR_NOFOLLOW)
                offset += strlen(name) + 1
            }
        }
    }
}
