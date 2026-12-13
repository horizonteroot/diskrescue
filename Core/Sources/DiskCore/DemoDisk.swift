import Foundation

/// A made-up disk, built in memory, for screenshots and for trying the app
/// without scanning anything. Nothing in it exists on disk.
public enum DemoDisk {
    /// Path and size in gigabytes. `~` is the home folder. A path ending in
    /// `/` is a folder of small files; anything else is one file or package.
    private static let items: [(String, Double)] = [
        ("/System/Library/", 11.8), ("/System/Applications/", 2.9), ("/System/iOSSupport/", 1.6),
        ("/Library/Application Support/", 4.2), ("/Library/Developer/CommandLineTools/", 2.7),
        ("/Library/Fonts/", 0.6), ("/Library/Audio/Apple Loops/", 3.1),
        ("/private/var/db/", 4.4), ("/private/var/folders/", 2.3), ("/usr/", 1.9),
        ("/opt/homebrew/Cellar/", 5.2), ("/opt/homebrew/Caskroom/", 0.7),

        ("/Applications/Xcode.app", 12.6), ("/Applications/Final Cut Pro.app", 5.9),
        ("/Applications/Logic Pro.app", 3.4), ("/Applications/Unity/Hub/Editor/", 8.2),
        ("/Applications/Android Studio.app", 3.1), ("/Applications/Docker.app", 2.1),
        ("/Applications/Microsoft Word.app", 2.3), ("/Applications/Microsoft Excel.app", 2.1),
        ("/Applications/Microsoft PowerPoint.app", 1.8), ("/Applications/Blender.app", 1.2),
        ("/Applications/Affinity Photo.app", 1.9), ("/Applications/Visual Studio Code.app", 0.6),
        ("/Applications/Slack.app", 0.5), ("/Applications/Spotify.app", 0.4),
        ("/Applications/Firefox.app", 0.4), ("/Applications/Zoom.app", 0.3),

        ("~/Movies/Holiday 2025/Day 1 - Arrival.mov", 8.7), ("~/Movies/Holiday 2025/Day 2 - Coast.mov", 7.9),
        ("~/Movies/Holiday 2025/Day 3 - Hike.mov", 6.4), ("~/Movies/Holiday 2025/Drone.mp4", 4.8),
        ("~/Movies/Holiday 2025/Timelapse.mp4", 2.2), ("~/Movies/Wedding film.fcpbundle", 24.5),
        ("~/Movies/Screen recordings/Tutorial part 1.mov", 3.6),
        ("~/Movies/Screen recordings/Tutorial part 2.mov", 3.1),
        ("~/Movies/Screen recordings/Demo take 4.mov", 1.9), ("~/Movies/Old phone videos/", 5.3),
        ("~/Pictures/Photos Library.photoslibrary", 36.8), ("~/Pictures/Exports/Portfolio 2024/", 3.9),
        ("~/Pictures/Exports/Prints/", 1.7), ("~/Pictures/Scans/", 0.9),
        ("~/Music/Logic/Album demos.logicx", 4.1), ("~/Music/Logic/Podcast.logicx", 2.6),
        ("~/Music/Music/Media/", 5.2),
        ("~/Documents/Projects/Archive 2019-2022.zip", 3.3), ("~/Documents/Projects/Client work/", 2.4),
        ("~/Documents/Taxes/", 0.4), ("~/Documents/Manuals/", 1.1),
        ("~/Desktop/Screenshots/", 1.3), ("~/Desktop/Presentation final v3.key", 1.2),
        ("~/Desktop/untitled folder/", 0.8),
        ("~/Downloads/DaVinci_Resolve_Studio.dmg", 5.8), ("~/Downloads/Unity-2023.2.dmg", 4.6),
        ("~/Downloads/ubuntu-24.04-desktop-arm64.iso", 2.9), ("~/Downloads/Xcode_26.xip", 3.2),
        ("~/Downloads/Conference talks.zip", 2.7), ("~/Downloads/Conference talks/", 2.8),
        ("~/Downloads/Blender-4.3.dmg", 0.4), ("~/Downloads/Invoices/", 0.2),

        ("~/Library/Caches/Homebrew/", 4.9), ("~/Library/Caches/com.spotify.client/", 3.4),
        ("~/Library/Caches/Google/Chrome/", 2.6), ("~/Library/Caches/Yarn/", 2.2),
        ("~/Library/Caches/pip/", 1.8), ("~/Library/Caches/org.swift.swiftpm/", 1.2),
        ("~/Library/Caches/com.tinyspeck.slackmacgap/", 0.9), ("~/Library/Caches/org.mozilla.firefox/", 1.4),
        ("~/Library/Caches/com.apple.Safari/", 1.1), ("~/Library/Caches/us.zoom.xos/", 0.5),
        ("~/Library/Developer/Xcode/DerivedData/Shop-bwyxkq/", 5.4),
        ("~/Library/Developer/Xcode/DerivedData/Notes-fhzlrm/", 3.8),
        ("~/Library/Developer/Xcode/DerivedData/Weather-cpdnva/", 2.9),
        ("~/Library/Developer/Xcode/iOS DeviceSupport/iPhone17,1 26.1/", 4.6),
        ("~/Library/Developer/Xcode/iOS DeviceSupport/iPhone16,2 18.6/", 4.1),
        ("~/Library/Developer/Xcode/Archives/2026-03-14/", 2.2),
        ("~/Library/Developer/Xcode/Archives/2026-09-02/", 2.5),
        ("~/Library/Developer/CoreSimulator/Devices/", 13.7),
        ("~/Library/Application Support/MobileSync/Backup/00008130-phone/", 17.9),
        ("~/Library/Application Support/MobileSync/Backup/00008103-tablet/", 9.3),
        ("~/Library/Application Support/Steam/steamapps/common/", 16.4),
        ("~/Library/Application Support/Code/User/workspaceStorage/", 2.1),
        ("~/Library/Application Support/Code/CachedData/", 0.7),
        ("~/Library/Application Support/Slack/Cache/", 0.8),
        ("~/Library/Application Support/Slack/IndexedDB/", 0.5),
        ("~/Library/Application Support/Google/Chrome/Default/", 3.2),
        ("~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", 19.6),
        ("~/Library/Messages/Attachments/", 9.4), ("~/Library/Mail/V10/", 6.1),
        ("~/Library/Logs/DiagnosticReports/", 0.5), ("~/Library/Logs/Unity/", 0.6),
        ("~/.Trash/Old renders/", 4.3), ("~/.Trash/installer.pkg", 1.6),
        ("~/.npm/_cacache/", 2.8), ("~/.gradle/caches/", 5.1),
        ("~/.ollama/models/blobs/", 12.4),
        ("~/Developer/shop/node_modules/", 1.9), ("~/Developer/shop/ios/", 0.9),
        ("~/Developer/blog/node_modules/", 1.3), ("~/Developer/game/Library/", 3.4),
        ("~/Developer/game/Assets/", 2.2),
    ]

    /// The result of "scanning" the made-up disk.
    public static func scan(home: String = NSHomeDirectory()) -> ScanResult {
        let now = Int64(Date().timeIntervalSince1970)
        let root = FileNode(name: "/", kind: .directory, modified: now, parent: nil)
        var stats = ScanStats()

        func directory(_ name: String, in parent: FileNode) -> FileNode {
            if let existing = parent.children.first(where: { $0.name == name }) { return existing }
            let node = FileNode(name: name, kind: .directory, modified: now, parent: parent)
            parent.children.append(node)
            stats.directories += 1
            return node
        }

        for (index, item) in items.enumerated() {
            let path = item.0.hasPrefix("~") ? home + item.0.dropFirst() : item.0
            let bytes = Int64(item.1 * 1_000_000_000)
            // Older the further down the list, so the age filters have something to show.
            let modified = now - Int64(index % 9) * 80 * 86_400 - 5 * 86_400
            var parts = path.split(separator: "/").map(String.init)
            let isLooseFolder = path.hasSuffix("/")
            let leafName = parts.removeLast()
            var node = root
            for part in parts {
                node = directory(part, in: node)
            }
            if isLooseFolder || FileNode.isPackageName(leafName) {
                let leaf = directory(leafName, in: node)
                let count = max(40, Int(item.1 * 2600))
                leaf.looseBytes = bytes
                leaf.looseCount = count
                leaf.size = bytes
                leaf.fileCount = count
                stats.files += count
            } else {
                let leaf = FileNode(name: leafName, kind: .file, modified: modified, parent: node)
                leaf.size = bytes
                leaf.fileCount = 1
                node.children.append(leaf)
                stats.files += 1
            }
            stats.bytes += bytes
        }

        @discardableResult
        func total(_ node: FileNode) -> (Int64, Int) {
            guard node.isDirectory, !node.children.isEmpty else { return (node.size, node.fileCount) }
            var size = node.looseBytes
            var count = node.looseCount
            for child in node.children {
                let (childSize, childCount) = total(child)
                size += childSize
                count += childCount
            }
            node.size = size
            node.fileCount = count
            node.children.sort { $0.size > $1.size }
            return (size, count)
        }
        total(root)
        stats.duration = 14.2
        return ScanResult(root: root, stats: stats)
    }
}
