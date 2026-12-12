import Foundation

/// Well-known places that tend to grow large, each with its own explanation
/// in the app of what it holds and how to shrink it.
public enum KnownLocation: String, CaseIterable, Sendable {
    case garmin
    case deviceBackups
    case simulators
    case xcode
    case docker
    case virtualMachines
    case aiModels
    case messages
    case mail
    case photoLibrary
    case autodesk
    case embeddedToolchains
    case nodeModules
    case videoCache
    case games
    case editorData
    case caches
    case trash
    case downloads
    case movies
    case music
    case pictures
    case desktop
    case documents
    case applications
    case system
}

/// A folder or file that takes a notable share of the scanned space.
public struct SpaceHog: Identifiable, Sendable {
    public let node: FileNode
    public let path: String
    public let size: Int64
    public let known: KnownLocation?
    public let verdict: SafetyVerdict

    public var id: String { path }
}

/// Works out where the space goes: the folders that matter, at the level
/// where it makes sense to talk about them.
public enum Advisor {
    public static func knownLocation(forPath path: String, home: String) -> KnownLocation? {
        if path == "/Applications" || path == home + "/Applications" { return .applications }
        for prefix in ["/System", "/private", "/usr", "/bin", "/sbin"] where SafetyClassifier.isInside(path, prefix) {
            return SafetyClassifier.isInside(path, "/usr/local") ? nil : .system
        }
        guard SafetyClassifier.isInside(path, home) else { return nil }
        let relative = String(path.dropFirst(home.count))
        func under(_ folder: String) -> Bool { SafetyClassifier.isInside(relative, folder) }
        func has(_ fragment: String) -> Bool { relative.contains(fragment) }

        if under("/Library/Application Support/Garmin") { return .garmin }
        if under("/Library/Application Support/MobileSync") { return .deviceBackups }
        if under("/Library/Developer/CoreSimulator") { return .simulators }
        if under("/Library/Developer") { return .xcode }
        if has("com.docker.docker") || under("/.docker") { return .docker }
        if has("vm_bundles") || under("/Parallels") || under("/Virtual Machines") || under("/.lima")
            || under("/.colima") || under("/.orbstack") || has(".utm") || has(".pvm") || has(".vmwarevm")
        {
            return .virtualMachines
        }
        if under("/.ollama") || under("/.lmstudio") || under("/.cache/huggingface") { return .aiModels }
        if under("/Library/Messages") { return .messages }
        if under("/Library/Mail") { return .mail }
        if has(".photoslibrary") { return .photoLibrary }
        if under("/Library/Application Support/Autodesk") { return .autodesk }
        if under("/.platformio") || under("/Library/Arduino15") || under("/.espressif") { return .embeddedToolchains }
        if has("/node_modules") { return .nodeModules }
        if has("CacheClip") || has("Media Cache") || under("/Library/Application Support/Adobe/Common") {
            return .videoCache
        }
        if under("/Library/Application Support/Steam") { return .games }
        if under("/Library/Application Support/Code") || under("/.vscode") { return .editorData }
        if under("/Library/Caches") || under("/.cache") { return .caches }
        if under("/.Trash") { return .trash }
        if under("/Downloads") { return .downloads }
        if under("/Movies") { return .movies }
        if under("/Music") { return .music }
        if under("/Pictures") { return .pictures }
        if under("/Desktop") { return .desktop }
        if under("/Documents") { return .documents }
        return nil
    }

    /// The biggest consumers of space, largest first.
    ///
    /// A folder is reported as a whole when it is a known location or when
    /// its size is spread over many items. When most of it sits in a few
    /// large items, those are examined instead, so the list names the real
    /// culprit and not just "Users" or "Library".
    /// - Parameter minimumSize: nothing smaller is ever reported.
    public static func spaceHogs(
        in root: FileNode, classifier: SafetyClassifier, limit: Int = 10, minimumSize: Int64 = 500 << 20
    ) -> [SpaceHog] {
        let threshold = max(Int64(Double(root.size) * 0.02), minimumSize)
        var hogs: [SpaceHog] = []

        func report(_ node: FileNode, _ path: String, _ known: KnownLocation?) {
            hogs.append(SpaceHog(node: node, path: path, size: node.size, known: known, verdict: classifier.classify(path)))
        }

        func visit(_ node: FileNode, depth: Int) {
            for child in node.children where child.size >= threshold {
                let path = child.path
                let known = knownLocation(forPath: path, home: classifier.home)
                // The personal folders are worth opening up when one item dominates them.
                let opensUp: Bool
                switch known {
                case nil: opensUp = true
                case .downloads, .movies, .music, .pictures, .desktop, .documents:
                    opensUp = path.split(separator: "/").count <= classifier.home.split(separator: "/").count + 1
                default: opensUp = false
                }
                guard child.isDirectory, !child.isPackage, opensUp, depth < 7 else {
                    report(child, path, known)
                    continue
                }
                let large = child.children.filter { $0.size >= threshold }
                let concentrated = large.reduce(Int64(0)) { $0 + $1.size }
                if Double(concentrated) >= Double(child.size) * 0.6 {
                    visit(child, depth: depth + 1)
                } else {
                    report(child, path, known)
                }
            }
        }

        visit(root, depth: 0)
        hogs.sort { $0.size > $1.size }
        return Array(hogs.prefix(limit))
    }
}
