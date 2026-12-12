import Foundation

/// Broad kind of a file, judged by its name.
public enum FileCategory: String, CaseIterable, Sendable {
    case screenshots
    case images
    case videos
    case audio
    case documents
    case archives
    case installers
    case apps
    case code
    case other
}

/// How long ago a file was last modified.
public enum AgeBucket: Int, CaseIterable, Sendable {
    case lastMonth
    case lastSixMonths
    case lastYear
    case lastTwoYears
    case older

    /// Upper limit in days; nil for the open-ended bucket.
    var maximumDays: Int? {
        switch self {
        case .lastMonth: return 30
        case .lastSixMonths: return 182
        case .lastYear: return 365
        case .lastTwoYears: return 730
        case .older: return nil
        }
    }
}

public struct FolderSummary: Sendable {
    public struct Tally: Sendable, Equatable {
        public var bytes: Int64 = 0
        public var count = 0
        public init() {}
    }

    public var total = Tally()
    public var categories: [FileCategory: Tally] = [:]
    public var ages: [AgeBucket: Tally] = [:]
    public init() {}
}

/// Describes the contents of a personal folder (Desktop, Documents,
/// Downloads) so it can be reviewed by type and by age. Expects a tree
/// scanned with a large-file threshold of 0, where every file has a node.
public enum FolderInsights {
    private static let ignoredNames: Set<String> = [".DS_Store", ".localized"]
    private static let screenshotPrefixes = [
        "Screenshot", "Screen Shot", "Screen Recording", "Captura de pantalla", "Captura de Pantalla",
        "Grabación de pantalla", "Grabación de Pantalla", "Bildschirmfoto", "Capture d’écran",
    ]
    private static let extensions: [FileCategory: Set<String>] = [
        .images: ["jpg", "jpeg", "png", "heic", "heif", "gif", "tif", "tiff", "bmp", "webp", "raw", "cr2", "cr3", "nef", "arw", "dng", "psd", "ai", "svg", "icns"],
        .videos: ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "webm", "mts", "m2ts", "mpg", "mpeg", "braw", "insv", "lrv", "360"],
        .audio: ["mp3", "m4a", "wav", "aiff", "aif", "flac", "aac", "ogg", "wma", "caf"],
        .documents: ["pdf", "doc", "docx", "xls", "xlsx", "xlsm", "ppt", "pptx", "pages", "numbers", "key", "txt", "rtf", "rtfd", "md", "csv", "odt", "ods", "odp", "epub"],
        .archives: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"],
        .installers: ["dmg", "pkg", "mpkg", "iso", "exe", "msi", "xip"],
        .apps: ["app"],
        .code: ["swift", "py", "js", "ts", "tsx", "jsx", "c", "h", "cpp", "hpp", "m", "java", "kt", "go", "rs", "rb", "php", "sh", "json", "yaml", "yml", "xml", "html", "css", "sql", "ipynb", "ino"],
    ]
    private static let categoryByExtension: [String: FileCategory] = {
        var table: [String: FileCategory] = [:]
        for (category, list) in extensions {
            for item in list { table[item] = category }
        }
        return table
    }()

    public static func category(ofName name: String) -> FileCategory {
        let fileExtension = (name as NSString).pathExtension.lowercased()
        let base = categoryByExtension[fileExtension] ?? .other
        if base == .images || base == .videos, screenshotPrefixes.contains(where: name.hasPrefix) {
            return .screenshots
        }
        return base
    }

    public static func ageBucket(modified: Int64, now: Date = Date()) -> AgeBucket {
        let days = (Int64(now.timeIntervalSince1970) - modified) / 86_400
        for bucket in AgeBucket.allCases {
            if let limit = bucket.maximumDays, days <= Int64(limit) { return bucket }
        }
        return .older
    }

    /// Every file below `root`, at any depth. Packages such as apps and
    /// photo libraries count as one item. Housekeeping files are left out.
    public static func items(in root: FileNode) -> [FileNode] {
        var found: [FileNode] = []
        var stack = [root]
        while let node = stack.popLast() {
            for child in node.children {
                if child.isDirectory && !child.isPackage {
                    stack.append(child)
                } else if !ignoredNames.contains(child.name) {
                    found.append(child)
                }
            }
        }
        return found
    }

    public static func summarize(_ items: [FileNode], now: Date = Date()) -> FolderSummary {
        var summary = FolderSummary()
        for item in items {
            summary.total.bytes += item.size
            summary.total.count += 1
            summary.categories[category(ofName: item.name), default: .init()].bytes += item.size
            summary.categories[category(ofName: item.name), default: .init()].count += 1
            summary.ages[ageBucket(modified: item.modified, now: now), default: .init()].bytes += item.size
            summary.ages[ageBucket(modified: item.modified, now: now), default: .init()].count += 1
        }
        return summary
    }

    /// Folders with nothing in them but housekeeping files; only the
    /// outermost of nested empty folders is returned.
    public static func emptyFolders(in root: FileNode) -> [FileNode] {
        var found: [FileNode] = []
        var stack = root.children.filter { $0.isDirectory && !$0.isPackage }
        while let node = stack.popLast() {
            if isEffectivelyEmpty(node) {
                found.append(node)
            } else {
                stack.append(contentsOf: node.children.filter { $0.isDirectory && !$0.isPackage })
            }
        }
        return found
    }

    private static func isEffectivelyEmpty(_ node: FileNode) -> Bool {
        guard !node.isInaccessible else { return false }
        return node.children.allSatisfy { child in
            if child.isDirectory { return !child.isPackage && isEffectivelyEmpty(child) }
            return ignoredNames.contains(child.name)
        }
    }

    /// Archives that sit next to a folder with the same name: most likely
    /// already extracted.
    public static func extractedArchives(in root: FileNode) -> [FileNode] {
        var found: [FileNode] = []
        var stack = [root]
        while let node = stack.popLast() {
            let folders = Set(node.children.filter { $0.isDirectory }.map(\.name))
            for child in node.children {
                if child.isDirectory {
                    if !child.isPackage { stack.append(child) }
                } else if category(ofName: child.name) == .archives {
                    var stem = (child.name as NSString).deletingPathExtension
                    if stem.hasSuffix(".tar") { stem = (stem as NSString).deletingPathExtension }
                    if folders.contains(stem) { found.append(child) }
                }
            }
        }
        return found
    }
}
