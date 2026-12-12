import DiskCore
import Foundation

// Command-line check of the scanner: prints timing, totals and the largest
// folders two levels deep.
//
//   diskrescue-scan [path] [--top N] [--duplicates]

var path = "/"
var top = 12
var findDuplicates = false
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    if argument == "--duplicates" {
        findDuplicates = true
    } else if argument == "--top", let value = arguments.next(), let number = Int(value) {
        top = number
    } else {
        path = argument
    }
}

func human(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

let scanner = DiskScanner()
do {
    let result = try scanner.scan(path)
    let stats = result.stats
    print("Scanned \(path) in \(String(format: "%.1f", stats.duration)) s")
    print("  \(human(stats.bytes)) in \(stats.files) files, \(stats.directories) folders")
    print("  unreadable: \(stats.inaccessible), other volumes skipped: \(stats.skippedMounts), cloud-only skipped: \(stats.skippedCloud)")
    if path == "/", let volume = VolumeInfo.startupDisk() {
        print("  disk reports \(human(volume.used)) used, \(human(volume.available)) available of \(human(volume.total))")
        print("  not accounted for by files: \(human(volume.used - stats.bytes))")
    }
    let classifier = SafetyClassifier()
    func label(_ node: FileNode) -> String {
        switch classifier.classify(node.path).level {
        case .safe: return "safe"
        case .review: return "review"
        case .protected: return "protected"
        }
    }
    for child in result.root.children.prefix(top) {
        print("\(human(child.size).padding(toLength: 10, withPad: " ", startingAt: 0)) \(child.path)  [\(label(child))]\(child.isInaccessible ? " (unreadable)" : "")")
        for grandchild in child.children.prefix(5) where grandchild.size > 0 {
            print("    \(human(grandchild.size).padding(toLength: 10, withPad: " ", startingAt: 0)) \(grandchild.name)  [\(label(grandchild))]")
        }
    }
    if findDuplicates {
        let started = Date()
        let groups = DuplicateFinder(classifier: classifier).find(in: result.root)
        let wasted = groups.reduce(Int64(0)) { $0 + $1.wasted }
        print("Duplicates: \(groups.count) groups, \(human(wasted)) in extra copies, found in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        for group in groups.prefix(top) {
            print("  \(group.files.count) x \(human(group.fileSize))  \(group.files[0].path)")
        }
    }
} catch {
    print("Scan failed: \(error)")
    exit(1)
}
