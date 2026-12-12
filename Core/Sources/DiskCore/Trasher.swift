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
}
