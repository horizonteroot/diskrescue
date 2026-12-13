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

@Suite struct CleanupTests {
    /// A scratch directory laid out like a home folder.
    private func makeHome() throws -> Scratch {
        let home = try Scratch()
        try home.file("Library/Caches/com.example.app/data.bin", bytes: 3 << 20)
        try home.file("Library/Caches/com.example.running/data.bin", bytes: 2 << 20)
        try home.file("Library/Caches/com.apple.system/data.bin", bytes: 2 << 20)
        try home.file("Library/Caches/tiny/data.bin", bytes: 1000)
        try home.file("Library/Caches/Homebrew/bottle.tar.gz", bytes: 2 << 20)
        try home.file(".cache/uv/archive.bin", bytes: 2 << 20)
        try home.file("Library/Application Support/Editor/Cache/blob.bin", bytes: 2 << 20)
        try home.file("Library/Application Support/Editor/User/settings.bin", bytes: 2 << 20)
        try home.file("Library/Application Support/Vendor/Browser/Default/Code Cache/js.bin", bytes: 2 << 20)
        try home.file("Library/Containers/com.example.boxed/Data/Library/Caches/c.bin", bytes: 2 << 20)
        try home.file("Library/Logs/Editor/old.log", bytes: 2 << 20)
        try home.file("Downloads/Setup.dmg", bytes: 2 << 20)
        try home.file("Downloads/holiday.mp4", bytes: 2 << 20)
        return home
    }

    @Test func findsRegenerableItemsByGroup() throws {
        let home = try makeHome()
        let root = try DiskScanner().scan(home.path).root
        let finder = CleanupFinder(home: home.path, runningApps: ["com.example.running", "Editor"])
        let groups = Dictionary(uniqueKeysWithValues: finder.find(in: root).map { ($0.kind, $0.items) })

        #expect(groups[.userCaches]?.map(\.title) == ["com.example.app", "com.example.running"])
        #expect(groups[.userCaches]?.map(\.inUse) == [false, true])
        #expect(Set(groups[.developerCaches]?.map(\.title) ?? []) == ["Homebrew", "uv"])
        #expect(
            Set(groups[.appCaches]?.map(\.title) ?? []) == [
                "Editor › Cache", "Vendor › Browser › Default › Code Cache", "com.example.boxed › Caches",
            ])
        #expect(groups[.appCaches]?.first { $0.title == "Editor › Cache" }?.inUse == true)
        #expect(groups[.logs]?.map(\.title) == ["Editor"])
        #expect(groups[.installers]?.map(\.title) == ["Setup.dmg"])
        #expect(groups[.xcode] == nil)

        // Everything offered outside installers is classified as safe.
        let classifier = SafetyClassifier(home: home.path)
        for (kind, items) in groups where kind != .installers {
            for item in items {
                #expect(classifier.classify(item.path).level == .safe, "\(item.path)")
            }
        }
        #expect(classifier.classify(home.path + "/Library/Application Support/Editor/User").level == .review)
    }

    @Test func attachRestoresWhatDetachRemoved() throws {
        let home = try makeHome()
        let root = try DiskScanner().scan(home.path).root
        let caches = try #require(root.descendant(atPath: home.path + "/Library/Caches"))
        let item = try #require(caches.children.first { $0.name == "com.example.app" })
        let size = root.size
        let count = root.fileCount

        item.detach()
        #expect(root.size == size - item.size)
        item.attach(to: caches)
        #expect(root.size == size)
        #expect(root.fileCount == count)
        #expect(caches.children.first === item)
        #expect(root.descendant(atPath: home.path + "/Library/Caches/com.example.app") === item)
    }

    @Test func emptiesATrashFolder() throws {
        let scratch = try Scratch()
        try scratch.file(".Trash/old.bin", bytes: 2 << 20)
        try scratch.file(".Trash/folder/inner.bin", bytes: 1000)
        try scratch.file("keep.bin", bytes: 1000)

        let root = try DiskScanner().scan(scratch.path).root
        let bin = TrashBin(home: scratch.path)
        #expect(bin.status()?.items == 2)

        let result = bin.empty()
        #expect(result.removed == 2)
        #expect(result.failed.isEmpty)
        #expect(bin.status() == TrashBin.Status(bytes: 0, items: 0))
        #expect(FileManager.default.fileExists(atPath: scratch.path + "/keep.bin"))

        let node = try #require(root.descendant(atPath: scratch.path + "/.Trash"))
        node.removeAllContents()
        #expect(node.size == 0)
        #expect(root.size == scratch.allocated("keep.bin"))
        #expect(root.fileCount == 1)
    }

    @Test func putsATrashedItemBack() throws {
        let scratch = try Scratch()
        let target = try scratch.file("folder/restore-me.bin", bytes: 10)
        let trasher = Trasher(classifier: SafetyClassifier(), scanRoot: scratch.path)
        guard case .trashed(let trashed?) = trasher.trash([target]).first?.result else {
            Issue.record("the file was not trashed")
            return
        }
        defer { try? FileManager.default.removeItem(at: trashed) }

        try Trasher.putBack(from: trashed, to: target)
        #expect(FileManager.default.fileExists(atPath: target))
        #expect(throws: Trasher.PutBackError.missingInTrash) { try Trasher.putBack(from: trashed, to: target) }

        // Never overwrites what is now at the original location.
        guard case .trashed(let again?) = trasher.trash([target]).first?.result else { return }
        defer { try? FileManager.default.removeItem(at: again) }
        try scratch.file("folder/restore-me.bin", bytes: 20)
        #expect(throws: Trasher.PutBackError.destinationExists) { try Trasher.putBack(from: again, to: target) }
    }
}

@Suite struct DuplicateTests {
    private func copy(_ source: String, to destination: String) throws {
        // A real copy, not a clone, so both files take their own space.
        try FileManager.default.createDirectory(
            atPath: (destination as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(contentsOf: URL(fileURLWithPath: source)).write(to: URL(fileURLWithPath: destination))
    }

    @Test func groupsFilesWithIdenticalContent() throws {
        let home = try Scratch()
        let original = try home.file("Documents/a.bin", bytes: 3 << 20)
        try copy(original, to: home.path + "/Documents/deeper/folder/a-copy.bin")
        try copy(original, to: home.path + "/Desktop/a-again.bin")
        try home.file("Documents/same-size-other-content.bin", bytes: 3 << 20)
        try home.file("Documents/unique.bin", bytes: 2 << 20)
        try copy(original, to: home.path + "/Library/Caches/com.example/cached.bin")
        try copy(original, to: home.path + "/Some.app/Contents/Resources/inside.bin")

        let root = try DiskScanner().scan(home.path).root
        let groups = DuplicateFinder(classifier: SafetyClassifier(home: home.path)).find(in: root)

        #expect(groups.count == 1)
        let group = try #require(groups.first)
        // Caches and app bundles are left out; shortest path comes first.
        #expect(group.files.map(\.name) == ["a.bin", "a-again.bin", "a-copy.bin"])
        #expect(group.fileSize == 3 << 20)
        #expect(group.wasted == home.allocated("Desktop/a-again.bin") * 2)
    }

    @Test func replacesADuplicateWithAClone() throws {
        let scratch = try Scratch()
        let original = try scratch.file("original.bin", bytes: 2 << 20)
        let duplicate = scratch.path + "/duplicate.bin"
        try copy(original, to: duplicate)
        let oldDate = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes([.modificationDate: oldDate, .posixPermissions: 0o600], ofItemAtPath: duplicate)
        #expect(setxattr(duplicate, "com.example.note", "kept", 4, 0, 0) == 0)

        let before = try DiskScanner().scan(scratch.path).root.size
        try Deduplicator.replaceWithClone(original: original, duplicate: duplicate)
        let after = try DiskScanner().scan(scratch.path).root

        #expect(before == scratch.allocated("original.bin") * 2)
        #expect(after.size == scratch.allocated("original.bin"))
        #expect(after.fileCount == 2)
        #expect(FileManager.default.contentsEqual(atPath: original, andPath: duplicate))
        let attributes = try FileManager.default.attributesOfItem(atPath: duplicate)
        #expect(attributes[.modificationDate] as? Date == oldDate)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(getxattr(duplicate, "com.example.note", nil, 0, 0, 0) == 4)
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).count == 2)
    }

    @Test func refusesToCloneDifferentContent() throws {
        let scratch = try Scratch()
        let original = try scratch.file("one.bin", bytes: 2 << 20)
        let other = try scratch.file("two.bin", bytes: 2 << 20)
        #expect(throws: Deduplicator.CloneError.contentDiffers) {
            try Deduplicator.replaceWithClone(original: original, duplicate: other)
        }
        #expect(throws: Deduplicator.CloneError.sameFile) {
            try Deduplicator.replaceWithClone(original: original, duplicate: original)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).count == 2)
    }

    @Test func markAsSharedKeepsTheFileButFreesItsSize() throws {
        let scratch = try Scratch()
        try scratch.file("a.bin", bytes: 2 << 20)
        try scratch.file("b.bin", bytes: 2 << 20)
        let root = try DiskScanner().scan(scratch.path).root
        let node = try #require(root.children.first)
        let size = root.size

        node.markAsShared()
        #expect(root.size == size - node.size)
        #expect(root.fileCount == 2)
        #expect(root.children.count == 1)
    }
}

@Suite struct LargeFileTests {
    @Test func listsBigUserFilesOnly() throws {
        let home = try Scratch()
        try home.file("Movies/big.mov", bytes: 6 << 20)
        try home.file("Movies/small.mov", bytes: 2 << 20)
        try home.file("Library/Caches/com.example/big-cache.bin", bytes: 6 << 20)
        try home.file("Tool.app/Contents/MacOS/big-binary", bytes: 6 << 20)

        let root = try DiskScanner().scan(home.path).root
        let files = LargeFileFinder.find(in: root, classifier: SafetyClassifier(home: home.path), minimumSize: 5 << 20)
        #expect(files.map(\.name) == ["big.mov"])
    }
}

@Suite struct AppCatalogTests {
    private func makeApp(_ scratch: Scratch, _ relative: String, id: String, name: String) throws {
        let contents = scratch.path + "/" + relative + "/Contents"
        try FileManager.default.createDirectory(atPath: contents, withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleShortVersionString": "1.2"]
        #expect(info.write(toFile: contents + "/Info.plist", atomically: true))
        try scratch.file(relative + "/Contents/MacOS/binary", bytes: 2 << 20)
    }

    @Test func listsAppsAndTheirLeftovers() throws {
        let home = try Scratch()
        try makeApp(home, "Applications/Editor.app", id: "com.example.editor", name: "Editor")
        try makeApp(home, "Applications/Suite/Editor Pro.app", id: "com.example.editor.pro", name: "Editor Pro")
        try home.file("Library/Application Support/Editor/state.bin", bytes: 2 << 20)
        try home.file("Library/Application Support/Editor Pro/state.bin", bytes: 2 << 20)
        try home.file("Library/Application Support/Editorial/state.bin", bytes: 2 << 20)
        try home.file("Library/Caches/com.example.editor/c.bin", bytes: 2 << 20)
        try home.file("Library/Caches/com.example.editor.helper/c.bin", bytes: 2 << 20)
        try home.file("Library/Caches/com.example.editor.pro/c.bin", bytes: 2 << 20)
        try home.file("Library/Preferences/com.example.editor.plist", bytes: 500)
        try home.file("Library/Preferences/com.example.editorial.plist", bytes: 500)
        try home.file("Library/Group Containers/group.com.example.editor/g.bin", bytes: 2 << 20)
        try home.file("Library/Saved Application State/com.example.editor.savedState/w.bin", bytes: 500)

        let root = try DiskScanner().scan(home.path).root
        let catalog = AppCatalog(home: home.path, applicationFolders: [home.path + "/Applications"])
        let apps = catalog.apps(in: root)
        #expect(Set(apps.map(\.name)) == ["Editor", "Editor Pro"])
        let editor = try #require(apps.first { $0.bundleID == "com.example.editor" })
        #expect(editor.version == "1.2")
        #expect(editor.size >= 2 << 20)

        let leftovers = catalog.leftovers(for: editor, otherBundleIDs: apps.map(\.bundleID), root: root)
        let names = Set(leftovers.map { $0.location + "/" + $0.name })
        #expect(
            names == [
                "Application Support/Editor", "Caches/com.example.editor", "Caches/com.example.editor.helper",
                "Preferences/com.example.editor.plist", "Group Containers/group.com.example.editor",
                "Saved Application State/com.example.editor.savedState",
            ])
        #expect(leftovers.first { $0.name == "com.example.editor.plist" }?.size ?? 0 > 0)
    }

    @Test func recognisesOrphanedIdentifiers() {
        #expect(AppCatalog.bundleIdentifier(fromEntryName: "com.Example.App") == "com.example.app")
        #expect(AppCatalog.bundleIdentifier(fromEntryName: "group.com.example.app") == "com.example.app")
        #expect(AppCatalog.bundleIdentifier(fromEntryName: "ABCDE12345.com.example.app") == "com.example.app")
        #expect(AppCatalog.bundleIdentifier(fromEntryName: "com.example.app.savedState") == "com.example.app")
        #expect(AppCatalog.bundleIdentifier(fromEntryName: "Editor") == nil)
        #expect(AppCatalog.bundleIdentifier(fromEntryName: "My Notes v2.0") == nil)
        #expect(AppCatalog.bundleIdentifier(fromEntryName: "com.example") == nil)

        let installed: Set<String> = ["com.example.editor", "org.sample.tool"]
        #expect(AppCatalog.isOrphan("com.gone.app", installed: installed))
        #expect(!AppCatalog.isOrphan("com.example.editor", installed: installed))
        #expect(!AppCatalog.isOrphan("com.example.other", installed: installed))  // same vendor
        #expect(!AppCatalog.isOrphan("com.apple.something", installed: installed))
    }

    @Test func cleanupListsOrphansWhenAppsAreKnown() throws {
        let home = try Scratch()
        try home.file("Library/Containers/com.gone.app/Data/file.bin", bytes: 2 << 20)
        try home.file("Library/Containers/com.example.editor/Data/file.bin", bytes: 2 << 20)
        try home.file("Library/Application Support/Plain Name/file.bin", bytes: 2 << 20)

        let root = try DiskScanner().scan(home.path).root
        let finder = CleanupFinder(home: home.path)
        #expect(finder.find(in: root).first { $0.kind == .orphans } == nil)
        let groups = finder.find(in: root, installedBundleIDs: ["com.example.editor"])
        let orphans = try #require(groups.first { $0.kind == .orphans })
        #expect(orphans.items.map(\.title) == ["Containers › com.gone.app"])
        #expect(!orphans.isRegenerable)
    }
}

@Suite struct FolderInsightsTests {
    @Test func categorisesByNameAndAge() {
        #expect(FolderInsights.category(ofName: "Holiday.JPG") == .images)
        #expect(FolderInsights.category(ofName: "Screenshot 2026-01-02 at 10.00.00.png") == .screenshots)
        #expect(FolderInsights.category(ofName: "Captura de pantalla 2026-01-02 a las 10.00.00.png") == .screenshots)
        #expect(FolderInsights.category(ofName: "Screen Recording 2026-01-02.mov") == .screenshots)
        #expect(FolderInsights.category(ofName: "Screenshot notes.txt") == .documents)
        #expect(FolderInsights.category(ofName: "Invoice.pdf") == .documents)
        #expect(FolderInsights.category(ofName: "backup.tar.gz") == .archives)
        #expect(FolderInsights.category(ofName: "Setup.dmg") == .installers)
        #expect(FolderInsights.category(ofName: "Tool.app") == .apps)
        #expect(FolderInsights.category(ofName: "no extension") == .other)

        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func bucket(daysAgo: Int64) -> AgeBucket {
            FolderInsights.ageBucket(modified: 2_000_000_000 - daysAgo * 86_400, now: now)
        }
        #expect(bucket(daysAgo: 3) == .lastMonth)
        #expect(bucket(daysAgo: 100) == .lastSixMonths)
        #expect(bucket(daysAgo: 300) == .lastYear)
        #expect(bucket(daysAgo: 500) == .lastTwoYears)
        #expect(bucket(daysAgo: 1500) == .older)
    }

    @Test func describesAFolderWithEveryFile() throws {
        let scratch = try Scratch()
        try scratch.file("report.pdf", bytes: 4000)
        try scratch.file("photos/a.jpg", bytes: 9000)
        try scratch.file("photos/b.jpg", bytes: 9000)
        try scratch.file("project.zip", bytes: 5000)
        try scratch.file("project/main.swift", bytes: 100)
        try scratch.file("Tool.app/Contents/MacOS/tool", bytes: 7000)
        try scratch.file("empty/nested/.DS_Store", bytes: 10)
        try scratch.file(".DS_Store", bytes: 10)

        var options = DiskScanner.Options()
        options.largeFileThreshold = 0
        let root = try DiskScanner(options: options).scan(scratch.path).root
        let items = FolderInsights.items(in: root)
        #expect(Set(items.map(\.name)) == ["report.pdf", "a.jpg", "b.jpg", "project.zip", "main.swift", "Tool.app"])

        let summary = FolderInsights.summarize(items)
        #expect(summary.total.count == 6)
        #expect(summary.categories[.images]?.count == 2)
        #expect(summary.categories[.images]?.bytes == scratch.allocated("photos/a.jpg") * 2)
        #expect(summary.categories[.apps]?.count == 1)
        #expect(summary.ages[.lastMonth]?.count == 6)

        #expect(FolderInsights.emptyFolders(in: root).map(\.name) == ["empty"])
        #expect(FolderInsights.extractedArchives(in: root).map(\.name) == ["project.zip"])
    }
}

@Suite struct AdvisorTests {
    @Test func recognisesKnownLocations() {
        let home = "/Users/someone"
        func known(_ relative: String) -> KnownLocation? {
            Advisor.knownLocation(forPath: home + relative, home: home)
        }
        #expect(known("/Library/Application Support/Garmin/Express/Maps") == .garmin)
        #expect(known("/Library/Application Support/MobileSync/Backup") == .deviceBackups)
        #expect(known("/Library/Developer/CoreSimulator/Devices") == .simulators)
        #expect(known("/Library/Developer/Xcode/Archives") == .xcode)
        #expect(known("/Library/Application Support/Tool/vm_bundles") == .virtualMachines)
        #expect(known("/Pictures/Photos Library.photoslibrary") == .photoLibrary)
        #expect(known("/Pictures/Scans") == .pictures)
        #expect(known("/code/site/node_modules") == .nodeModules)
        #expect(known("/Downloads") == .downloads)
        #expect(known("/Library/Application Support/Unknown Vendor") == nil)
        #expect(Advisor.knownLocation(forPath: "/Applications", home: home) == .applications)
        #expect(Advisor.knownLocation(forPath: "/System/Library", home: home) == .system)
        #expect(Advisor.knownLocation(forPath: "/usr/local/lib", home: home) == nil)
    }

    @Test func namesTheRealCulpritNotItsParents() throws {
        let home = try Scratch()
        // One dominant chain: Library > Application Support > Garmin.
        try home.file("Library/Application Support/Garmin/Express/Maps/a.img", bytes: 30 << 20)
        try home.file("Library/Application Support/Garmin/Express/Maps/b.img", bytes: 30 << 20)
        try home.file("Library/Application Support/Vendor/data.bin", bytes: 12 << 20)
        // Size spread over many items: reported at the folder itself.
        for index in 0..<12 {
            try home.file("Projects/item-\(index).bin", bytes: 2 << 20)
        }
        try home.file("Downloads/big-video.mov", bytes: 20 << 20)
        try home.file("Downloads/note.txt", bytes: 1000)
        try home.file("small/tiny.bin", bytes: 1 << 20)

        let root = try DiskScanner().scan(home.path).root
        let classifier = SafetyClassifier(home: home.path)
        #expect(Advisor.spaceHogs(in: root, classifier: classifier).isEmpty)  // nothing reaches 500 MB

        let hogs = Advisor.spaceHogs(in: root, classifier: classifier, minimumSize: 5 << 20)
        #expect(hogs.map { String($0.path.dropFirst(home.path.count + 1)) } == [
            "Library/Application Support/Garmin", "Projects", "Downloads/big-video.mov",
            "Library/Application Support/Vendor/data.bin",
        ])
        #expect(hogs.map(\.known) == [.garmin, nil, .downloads, nil])
        #expect(hogs.first?.size == home.allocated("Library/Application Support/Garmin/Express/Maps/a.img") * 2)
    }
}

@Suite struct ScanHistoryTests {
    private func snapshot(_ sizes: [String: Int64], at seconds: TimeInterval, free: Int64? = nil, access: Bool = true)
        -> ScanSnapshot
    {
        ScanSnapshot(
            date: Date(timeIntervalSince1970: seconds), rootPath: "/r", totalBytes: sizes["/r"] ?? 0,
            freeBytes: free, fullDiskAccess: access, minimumSize: 50, sizes: sizes)
    }

    @Test func captureRecordsItemsAboveTheMinimumAndTreatsPackagesAsOne() throws {
        let scratch = try Scratch()
        try scratch.file("big/a.bin", bytes: 300_000)
        try scratch.file("big/deep/b.bin", bytes: 200_000)
        try scratch.file("small/c.bin", bytes: 10_000)
        try scratch.file("Tool.app/Contents/d.bin", bytes: 250_000)
        var options = DiskScanner.Options()
        options.largeFileThreshold = 0
        let root = try DiskScanner(options: options).scan(scratch.path).root

        let snapshot = ScanSnapshot.capture(root: root, freeBytes: 5, minimumSize: 100_000)
        #expect(snapshot.rootPath == scratch.path)
        #expect(snapshot.totalBytes == root.size)
        #expect(snapshot.sizes[scratch.path] == root.size)
        #expect(snapshot.sizes[scratch.path + "/big"] != nil)
        #expect(snapshot.sizes[scratch.path + "/big/a.bin"] == scratch.allocated("big/a.bin"))
        #expect(snapshot.sizes[scratch.path + "/big/deep/b.bin"] != nil)
        #expect(snapshot.sizes[scratch.path + "/small"] == nil)
        #expect(snapshot.sizes[scratch.path + "/Tool.app"] != nil)
        #expect(snapshot.sizes[scratch.path + "/Tool.app/Contents"] == nil)

        let shallow = ScanSnapshot.capture(root: root, minimumSize: 100_000, maxDepth: 1)
        #expect(shallow.sizes[scratch.path + "/big"] != nil)
        #expect(shallow.sizes[scratch.path + "/big/a.bin"] == nil)
    }

    @Test func comparisonPointsAtTheDeepestPlaceResponsible() throws {
        let before = snapshot(
            ["/r": 5000, "/r/a": 3000, "/r/a/x": 2000, "/r/a/y": 1000, "/r/b": 1500, "/r/gone": 500], at: 1000,
            free: 900)
        let after = snapshot(
            ["/r": 6600, "/r/a": 4000, "/r/a/x": 3000, "/r/a/y": 1000, "/r/b": 1650, "/r/c": 400, "/r/c/new": 380,
             "/r/spread": 550, "/r/spread/p": 60, "/r/spread/q": 60], at: 2000, free: 700)
        let comparison = try #require(ScanComparison(previous: before, current: after, minimumDelta: 100))

        #expect(comparison.totalDelta == 1600)
        #expect(comparison.freeDelta == -200)
        #expect(!comparison.accessChanged)
        // /r/a is explained by /r/a/x and /r/c by /r/c/new; /r/spread grew
        // in pieces too small to count, so the folder itself is reported.
        #expect(comparison.changes.map(\.path) == ["/r/a/x", "/r/spread", "/r/gone", "/r/c/new", "/r/b"])
        let gone = try #require(comparison.changes.first { $0.path == "/r/gone" })
        #expect(gone.after == nil && gone.delta == -500)
        let new = try #require(comparison.changes.first { $0.path == "/r/c/new" })
        #expect(new.before == nil && new.delta == 380)

        #expect(ScanComparison(previous: before, current: after, minimumDelta: 100, limit: 2)?.changes.count == 2)
    }

    @Test func comparisonNeedsTheSameRootAndFlagsAccessChanges() {
        let before = snapshot(["/r": 10], at: 1, access: false)
        var other = snapshot(["/r": 10], at: 2)
        #expect(ScanComparison(previous: before, current: other)?.accessChanged == true)
        #expect(ScanComparison(previous: before, current: other)?.freeDelta == nil)
        other.rootPath = "/elsewhere"
        #expect(ScanComparison(previous: before, current: other) == nil)
    }

    @Test func storeKeepsSnapshotsPerRootAndThinsOldOnes() throws {
        let scratch = try Scratch()
        var store = ScanHistoryStore(directory: URL(fileURLWithPath: scratch.path + "/history"))
        store.keepRecent = 2
        store.keepTotal = 3
        #expect(store.entries(forRoot: "/r").isEmpty)

        let day: TimeInterval = 86_400
        // Three scans on day 10, then one on each of days 11, 12 and 13.
        for seconds in [10 * day, 10 * day + 60, 10 * day + 120, 11 * day, 12 * day, 13 * day] {
            try store.save(snapshot(["/r": Int64(seconds)], at: seconds))
        }
        var elsewhere = snapshot(["/r": 1], at: 5 * day)
        elsewhere.rootPath = "/elsewhere"
        try store.save(elsewhere)

        let entries = store.entries(forRoot: "/r")
        // The two newest, then one a day until three are kept in total.
        #expect(entries.map(\.date.timeIntervalSince1970) == [13 * day, 12 * day, 11 * day])
        #expect(store.load(entries[0])?.sizes["/r"] == Int64(13 * day))
        #expect(store.entries(forRoot: "/elsewhere").count == 1)
    }
}

@Suite struct DemoDiskTests {
    @Test func madeUpDiskIsAConsistentTree() throws {
        let home = "/Users/someone"
        let scan = DemoDisk.scan(home: home)
        #expect(scan.root.path == "/")
        #expect(scan.root.size == scan.stats.bytes)
        #expect(scan.root.fileCount == scan.stats.files)
        #expect(scan.root.size == scan.root.children.reduce(0) { $0 + $1.size })
        let caches = try #require(scan.root.descendant(atPath: home + "/Library/Caches"))
        #expect(caches.children.count > 5)
        #expect(caches.children.map(\.size) == caches.children.map(\.size).sorted(by: >))
        let groups = CleanupFinder(home: home).find(in: scan.root)
        #expect(groups.contains { $0.kind == .developerCaches })
        #expect(groups.contains { $0.kind == .installers })
    }
}
