import Foundation

/// One entry of the scanned tree.
///
/// Only directories and files at or above the scanner's large-file threshold
/// get a node. Smaller files are folded into their directory's `looseBytes`
/// and `looseCount`, which keeps a whole-disk tree small enough to hold in
/// memory and to draw.
///
/// During a scan each node is written by exactly one worker thread; after the
/// scan the tree is only mutated from the caller's thread (`detach`).
public final class FileNode: @unchecked Sendable, Identifiable {
    public enum Kind: UInt8, Sendable {
        case directory
        case file
    }

    /// Last path component. The root node holds the full root path.
    public let name: String
    public let kind: Kind
    /// Looks like a single item in Finder (`.app`, `.photoslibrary`, ...).
    public let isPackage: Bool
    /// Modification time, seconds since 1970.
    public let modified: Int64
    /// A cloud placeholder: listed in the folder but with no content on
    /// this Mac. Reading it would download it.
    public let isCloudOnly: Bool

    public internal(set) weak var parent: FileNode?
    public internal(set) var children: [FileNode] = []

    /// Allocated bytes of this entry and everything below it.
    public internal(set) var size: Int64 = 0
    /// Number of regular files at or below this entry.
    public internal(set) var fileCount: Int = 0
    /// Allocated bytes of the small files directly inside this directory.
    public internal(set) var looseBytes: Int64 = 0
    /// Number of small files directly inside this directory.
    public internal(set) var looseCount: Int = 0
    /// The directory could not be opened (usually a privacy restriction).
    public internal(set) var isInaccessible = false

    public var id: ObjectIdentifier { ObjectIdentifier(self) }
    public var isDirectory: Bool { kind == .directory }

    init(name: String, kind: Kind, modified: Int64, parent: FileNode?, isCloudOnly: Bool = false) {
        self.isCloudOnly = isCloudOnly
        self.name = name
        self.kind = kind
        self.modified = modified
        self.parent = parent
        self.isPackage = kind == .directory && FileNode.isPackageName(name)
    }

    /// Absolute path, rebuilt from the chain of parents.
    public var path: String {
        var parts: [String] = []
        var cursor: FileNode? = self
        while let node = cursor {
            parts.append(node.name)
            cursor = node.parent
        }
        let root = parts.removeLast()
        guard !parts.isEmpty else { return root }
        return (root == "/" ? "" : root) + "/" + parts.reversed().joined(separator: "/")
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    /// Ancestors from the root down to this node's parent.
    public var ancestors: [FileNode] {
        var chain: [FileNode] = []
        var cursor = parent
        while let node = cursor {
            chain.append(node)
            cursor = node.parent
        }
        return chain.reversed()
    }

    public func isDescendant(of other: FileNode) -> Bool {
        var cursor = parent
        while let node = cursor {
            if node === other { return true }
            cursor = node.parent
        }
        return false
    }

    /// Removes this node from the tree and subtracts its totals from every
    /// ancestor. Call after the item has actually been removed from disk.
    public func detach() {
        guard let parent else { return }
        if let index = parent.children.firstIndex(where: { $0 === self }) {
            parent.children.remove(at: index)
        }
        var cursor: FileNode? = parent
        while let node = cursor {
            node.size -= size
            node.fileCount -= fileCount
            cursor = node.parent
        }
        self.parent = nil
    }

    /// Puts a detached node back under `parent`, the reverse of `detach`.
    public func attach(to parent: FileNode) {
        guard self.parent == nil else { return }
        let index = parent.children.firstIndex { $0.size < size } ?? parent.children.count
        parent.children.insert(self, at: index)
        self.parent = parent
        var cursor: FileNode? = parent
        while let node = cursor {
            node.size += size
            node.fileCount += fileCount
            cursor = node.parent
        }
    }

    /// Empties this directory in the tree after its contents were removed
    /// from disk.
    public func removeAllContents() {
        let removedSize = size
        let removedCount = fileCount
        for child in children {
            child.parent = nil
        }
        children = []
        looseBytes = 0
        looseCount = 0
        var cursor: FileNode? = self
        while let node = cursor {
            node.size -= removedSize
            node.fileCount -= removedCount
            cursor = node.parent
        }
    }

    /// Calls `body` for every file node below this one. Packages are not
    /// entered unless `descendInto` says so.
    public func forEachFile(descendInto: (FileNode) -> Bool = { !$0.isPackage }, _ body: (FileNode) -> Void) {
        var stack = [self]
        while let node = stack.popLast() {
            for child in node.children {
                if !child.isDirectory {
                    body(child)
                } else if descendInto(child) {
                    stack.append(child)
                }
            }
        }
    }

    /// Records that this file now shares its storage with a clone: it stays
    /// on disk but no longer takes space of its own, so it leaves the map.
    public func markAsShared() {
        guard let parent, kind == .file else { return }
        parent.children.removeAll { $0 === self }
        parent.looseCount += 1
        var cursor: FileNode? = parent
        while let node = cursor {
            node.size -= size
            cursor = node.parent
        }
        self.parent = nil
    }

    /// The node for an absolute path at or below this one, if it has a node.
    public func descendant(atPath target: String) -> FileNode? {
        let base = path
        if target == base { return self }
        let prefix = base == "/" ? "/" : base + "/"
        guard target.hasPrefix(prefix) else { return nil }
        var node = self
        for component in target.dropFirst(prefix.count).split(separator: "/") {
            guard let next = node.children.first(where: { $0.name == component }) else { return nil }
            node = next
        }
        return node
    }

    private static let packageExtensions: Set<String> = [
        "app", "appex", "bundle", "framework", "plugin", "kext", "xpc",
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary",
        "fcpbundle", "logicx", "band", "xcarchive", "xcodeproj",
        "xcworkspace", "playground", "lrdata", "lrlibrary", "sparsebundle",
        "pkg", "mpkg", "prefPane", "qlgenerator", "saver", "component", "vst3",
    ]

    static func isPackageName(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = name[name.index(after: dot)...]
        return packageExtensions.contains(String(ext)) || packageExtensions.contains(ext.lowercased())
    }
}
