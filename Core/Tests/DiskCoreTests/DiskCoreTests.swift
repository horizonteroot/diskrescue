import Darwin
import Foundation
import Testing

@testable import DiskCore

/// A scratch directory removed when the test ends.
final class Scratch {
    let path: String

    init() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        path = base + "/diskrescue-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: path)
    }

    @discardableResult
    func file(_ relative: String, bytes: Int) throws -> String {
        let full = path + "/" + relative
        try FileManager.default.createDirectory(
            atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Random content, so the filesystem cannot store it compressed or sparse.
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, bytes) }
        try data.write(to: URL(fileURLWithPath: full))
        return full
    }

    func allocated(_ relative: String) -> Int64 {
        var info = stat()
        lstat(path + "/" + relative, &info)
        return Int64(info.st_blocks) * 512
    }
}

@Suite struct ScannerTests {
    @Test func sumsAllocatedSizesAndFoldsSmallFiles() throws {
        let scratch = try Scratch()
        try scratch.file("a/big.bin", bytes: 3 << 20)
        try scratch.file("a/small-1.txt", bytes: 5000)
        try scratch.file("a/small-2.txt", bytes: 70000)
        try scratch.file("b/c/deep.bin", bytes: 2 << 20)
        try scratch.file("top.txt", bytes: 10)

        let root = try DiskScanner().scan(scratch.path).root
        let expected = ["a/big.bin", "a/small-1.txt", "a/small-2.txt", "b/c/deep.bin", "top.txt"]
            .reduce(Int64(0)) { $0 + scratch.allocated($1) }

        #expect(root.size == expected)
        #expect(root.fileCount == 5)
        #expect(root.children.map(\.name) == ["a", "b"])  // sorted by size
        #expect(root.looseCount == 1)

        let a = try #require(root.children.first)
        #expect(a.children.map(\.name) == ["big.bin"])
        #expect(a.looseCount == 2)
        #expect(a.looseBytes == scratch.allocated("a/small-1.txt") + scratch.allocated("a/small-2.txt"))
        #expect(a.children[0].path == scratch.path + "/a/big.bin")
    }

    @Test func countsHardLinksAndClonesOnce() throws {
        let scratch = try Scratch()
        let original = try scratch.file("original.bin", bytes: 2 << 20)
        #expect(link(original, scratch.path + "/hardlink.bin") == 0)
        #expect(clonefile(original, scratch.path + "/clone.bin", 0) == 0)

        let root = try DiskScanner().scan(scratch.path).root
        #expect(root.fileCount == 3)
        #expect(root.size == scratch.allocated("original.bin"))
    }

    @Test func doesNotFollowSymbolicLinks() throws {
        let scratch = try Scratch()
        let outside = try Scratch()
        try outside.file("elsewhere.bin", bytes: 2 << 20)
        try scratch.file("inside.bin", bytes: 1 << 20)
        try FileManager.default.createSymbolicLink(atPath: scratch.path + "/link", withDestinationPath: outside.path)

        let root = try DiskScanner().scan(scratch.path).root
        #expect(root.children.map(\.name) == ["inside.bin"])
        #expect(root.size == scratch.allocated("inside.bin"))
    }

    @Test func rejectsAFileAsRoot() throws {
        let scratch = try Scratch()
        let file = try scratch.file("file.bin", bytes: 10)
        #expect(throws: ScanError.notADirectory(file)) { try DiskScanner().scan(file) }
    }

    @Test func detachUpdatesAncestors() throws {
        let scratch = try Scratch()
        try scratch.file("a/big.bin", bytes: 3 << 20)
        try scratch.file("a/sub/other.bin", bytes: 2 << 20)
        try scratch.file("keep.bin", bytes: 1 << 20)

        let root = try DiskScanner().scan(scratch.path).root
        let a = try #require(root.children.first { $0.name == "a" })
        let sub = try #require(a.children.first { $0.name == "sub" })
        let before = root.size
        let removed = sub.size

        sub.detach()
        #expect(root.size == before - removed)
        #expect(a.size == scratch.allocated("a/big.bin"))
        #expect(root.fileCount == 2)
        #expect(a.children.map(\.name) == ["big.bin"])
    }
}

@Suite struct TreemapTests {
    @Test func squarifyFillsTheRectangleWithoutOverlap() {
        let rect = CGRect(x: 10, y: 20, width: 600, height: 400)
        let weights: [Double] = [6, 6, 4, 3, 2, 2, 1]
        let scale = Double(rect.width * rect.height) / weights.reduce(0, +)
        let areas = weights.map { $0 * scale }
        let rects = Treemap.squarify(areas, in: rect)

        for (area, item) in zip(areas, rects) {
            #expect(abs(Double(item.width * item.height) - area) < 0.01)
            #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(item))
        }
        for i in rects.indices {
            for j in rects.indices where j > i {
                let overlap = rects[i].intersection(rects[j])
                #expect(overlap.isNull || overlap.width * overlap.height < 0.01)
            }
        }
    }

    @Test func layoutNestsChildrenInsideTheirFolder() throws {
        let scratch = try Scratch()
        try scratch.file("a/one.bin", bytes: 4 << 20)
        try scratch.file("a/two.bin", bytes: 2 << 20)
        try scratch.file("b.bin", bytes: 3 << 20)
        try scratch.file("small.txt", bytes: 300_000)

        let root = try DiskScanner().scan(scratch.path).root
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        let cells = Treemap.layout(root: root, in: bounds)

        let folder = try #require(cells.first { $0.node.name == "a" })
        #expect(folder.kind == .container)
        let one = try #require(cells.first { $0.node.name == "one.bin" })
        #expect(one.kind == .leaf)
        #expect(one.depth == 2)
        #expect(folder.rect.contains(one.rect))
        #expect(cells.contains { $0.kind == .looseFiles && $0.node === root })
        for cell in cells {
            #expect(bounds.insetBy(dx: -0.01, dy: -0.01).contains(cell.rect))
        }
    }
}

@Suite struct SafetyTests {
    let classifier = SafetyClassifier(home: "/Users/someone")

    @Test func classifiesKnownLocations() {
        #expect(classifier.classify("/System/Library/Fonts").level == .protected)
        #expect(classifier.classify("/private/var/db/thing").level == .protected)
        #expect(classifier.classify("/Users/someone/Library").level == .protected)
        #expect(classifier.classify("/Users/someone/Library/Caches").level == .protected)
        #expect(classifier.classify("/Users/someone/Library/Caches/com.example") == SafetyVerdict(level: .safe, reason: .cache))
        #expect(classifier.classify("/Users/someone/.cache/uv/archive") == SafetyVerdict(level: .safe, reason: .cache))
        #expect(classifier.classify("/Users/someone/.Trash/old.zip") == SafetyVerdict(level: .safe, reason: .trash))
        #expect(classifier.classify("/Users/someone/Library/Developer/Xcode/DerivedData/App-abc").reason == .buildArtifacts)
        #expect(classifier.classify("/Users/someone/code/site/node_modules") == SafetyVerdict(level: .review, reason: .dependencies))
        #expect(classifier.classify("/Users/someone/Downloads/Setup.DMG").reason == .installer)
        #expect(classifier.classify("/Users/someone/Downloads/holiday.mp4").reason == .userData)
        #expect(classifier.classify("/Applications/Some App.app").reason == .application)
        #expect(classifier.classify("/Users/someone/Library/Application Support/Vendor").reason == .appData)
        #expect(classifier.classify("/usr/local/bin/tool").level == .review)
        #expect(classifier.classify("/usr/bin/tool").level == .protected)
        // A similar name must not match a safe root.
        #expect(classifier.classify("/Users/someone/Library/CachesBackup/x").level == .review)
    }

    @Test func detectsFoldersThatContainEssentialOnes() {
        #expect(classifier.containsEssential("/Users"))
        #expect(classifier.containsEssential("/Users/someone"))
        #expect(!classifier.containsEssential("/Users/someone/Downloads/old"))
        #expect(!classifier.containsEssential("/Users/someone/Library/Caches/com.example"))
    }
}

@Suite struct TrasherTests {
    @Test func refusesProtectedAndOutOfScanPaths() throws {
        let scratch = try Scratch()
        let target = try scratch.file("target.bin", bytes: 10)
        try FileManager.default.createSymbolicLink(atPath: scratch.path + "/link", withDestinationPath: target)
        let home = NSHomeDirectory()

        let trasher = Trasher(classifier: SafetyClassifier(), scanRoot: scratch.path)
        #expect(trasher.refusal(for: scratch.path) == .outsideScan)
        #expect(trasher.refusal(for: home + "/Documents") == .outsideScan)
        #expect(trasher.refusal(for: scratch.path + "/missing") == .missing)
        #expect(trasher.refusal(for: scratch.path + "/link") == .symbolicLink)
        #expect(trasher.refusal(for: target) == nil)

        let wide = Trasher(classifier: SafetyClassifier(), scanRoot: "/")
        #expect(wide.refusal(for: "/System/Library") == .protected)
        #expect(wide.refusal(for: home) == .protected)
        #expect(wide.refusal(for: home + "/Library/Caches") == .protected)
        #expect(wide.refusal(for: (home as NSString).deletingLastPathComponent) == .protected)
    }

    @Test func movesAFileToTheTrash() throws {
        let scratch = try Scratch()
        let target = try scratch.file("disposable.bin", bytes: 10)

        let trasher = Trasher(classifier: SafetyClassifier(), scanRoot: scratch.path)
        let outcome = try #require(trasher.trash([target]).first)
        #expect(outcome.succeeded)
        #expect(!FileManager.default.fileExists(atPath: target))
        if case .trashed(let destination?) = outcome.result {
            try? FileManager.default.removeItem(at: destination)
        }
    }
}
