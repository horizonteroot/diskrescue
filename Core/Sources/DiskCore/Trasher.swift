import Darwin
import Foundation

public struct TrashOutcome: Sendable {
    public enum Result: Sendable, Equatable {
        /// Moved to the Trash; the associated value is its new location.
        case trashed(URL?)
        case refused(RefusalReason)
        case failed(String)
    }

    public enum RefusalReason: String, Sendable {
        case protected
        case containsEssentialFolder
        case symbolicLink
        case missing
        case outsideScan
    }

    public let path: String
    public let result: Result

    public var succeeded: Bool {
        if case .trashed = result { return true }
        return false
    }
}

/// Moves items to the Trash, never deleting anything permanently. Every path
/// is checked again right before it is moved.
public struct Trasher: Sendable {
    private let classifier: SafetyClassifier
    private let scanRoot: String

    /// - Parameter scanRoot: only paths strictly inside this folder are accepted.
    public init(classifier: SafetyClassifier, scanRoot: String) {
        self.classifier = classifier
        self.scanRoot = scanRoot
    }

    public func refusal(for path: String) -> TrashOutcome.RefusalReason? {
        let prefix = scanRoot == "/" ? "/" : scanRoot + "/"
        guard path.hasPrefix(prefix), path != scanRoot, !path.contains("/../") else { return .outsideScan }
        if classifier.classify(path).level == .protected { return .protected }
        if classifier.containsEssential(path) { return .containsEssentialFolder }
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        if info.st_mode & S_IFMT == S_IFLNK { return .symbolicLink }
        return nil
    }

    public func trash(_ paths: [String]) -> [TrashOutcome] {
        paths.map { path in
            if let reason = refusal(for: path) {
                return TrashOutcome(path: path, result: .refused(reason))
            }
            do {
                var destination: NSURL?
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &destination)
                return TrashOutcome(path: path, result: .trashed(destination as URL?))
            } catch {
                return TrashOutcome(path: path, result: .failed(error.localizedDescription))
            }
        }
    }

    public enum PutBackError: Error, Equatable {
        case missingInTrash
        case destinationExists
        case parentMissing
    }

    /// Moves a trashed item back to where it was. Never overwrites.
    public static func putBack(from trashed: URL, to originalPath: String) throws {
        let manager = FileManager.default
        var info = stat()
        guard lstat(trashed.path, &info) == 0 else { throw PutBackError.missingInTrash }
        guard lstat(originalPath, &info) != 0 else { throw PutBackError.destinationExists }
        let parent = (originalPath as NSString).deletingLastPathComponent
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: parent, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PutBackError.parentMissing
        }
        try manager.moveItem(at: trashed, to: URL(fileURLWithPath: originalPath))
    }
}

/// The user's Trash. Emptying it is the only permanent deletion in the app.
public struct TrashBin: Sendable {
    public struct Status: Sendable, Equatable {
        public let bytes: Int64
        public let items: Int
    }

    public let path: String

    public init(home: String = NSHomeDirectory()) {
        path = home + "/.Trash"
    }

    public init(path: String) {
        self.path = path
    }

    /// Size and number of top-level items, or nil when macOS does not let
    /// the app read the Trash (Full Disk Access is off).
    public func status() -> Status? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        let items = names.filter { $0 != ".DS_Store" }.count
        let bytes = (try? DiskScanner().scan(path).root.size) ?? 0
        return Status(bytes: bytes, items: items)
    }

    /// Permanently deletes everything in the Trash.
    /// - Returns: how many top-level items were deleted and which failed.
    public func empty() -> (removed: Int, failed: [String]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return (0, []) }
        var removed = 0
        var failed: [String] = []
        for name in names where !name.contains("/") && name != "." && name != ".." {
            do {
                try FileManager.default.removeItem(atPath: path + "/" + name)
                if name != ".DS_Store" { removed += 1 }
            } catch {
                failed.append(name)
            }
        }
        return (removed, failed)
    }
}
