import AppKit
import DiskCore
import Observation
import SwiftUI

/// A treemap cell together with what the views need to draw it.
struct DisplayCell {
    let cell: TreemapCell
    let verdict: SafetyVerdict
    /// 0...1, varies between neighbours so adjacent blocks stay distinguishable.
    let shade: Double
}

/// Something to move to the Trash. The node is optional because leftovers
/// of an app are found on disk and may be too small to be on the map.
struct TrashTarget {
    let path: String
    let name: String
    let size: Int64
    let node: FileNode?

    init(node: FileNode) {
        path = node.path
        name = node.name
        size = node.size
        self.node = node
    }

    init(path: String, size: Int64, node: FileNode?) {
        self.path = path
        name = (path as NSString).lastPathComponent
        self.size = size
        self.node = node
    }
}

/// Something moved to the Trash in this session that can still be put back.
struct TrashRecord: Identifiable {
    let id = UUID()
    let name: String
    let size: Int64
    let originalPath: String
    let trashURL: URL
    /// The detached nodes and where they were, one per tree that showed the item.
    let placements: [(node: FileNode, parent: FileNode)]
}

/// The personal folders that get their own review tool.
enum UserFolder: String, CaseIterable, Identifiable {
    case desktop
    case documents
    case downloads

    var id: String { rawValue }

    var path: String {
        switch self {
        case .desktop: return NSHomeDirectory() + "/Desktop"
        case .documents: return NSHomeDirectory() + "/Documents"
        case .downloads: return NSHomeDirectory() + "/Downloads"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    enum Phase {
        case welcome
        case scanning
        case ready
    }

    enum Mode: Hashable {
        case overview
        case map
        case cleanup
        case folders
        case apps
        case largeFiles
        case duplicates
    }

    enum DuplicateState {
        case idle
        case searching
        case done
    }

    var phase: Phase = .welcome
    var mode: Mode = .overview

    // Map
    private(set) var root: FileNode?
    private(set) var folder: FileNode?
    var selection: FileNode?
    private(set) var hovered: FileNode?
    private(set) var hoveredRect: CGRect?
    /// Bumped whenever a tree changes, so views and the layout refresh.
    private(set) var revision = 0
    private(set) var progress = DiskScanner.Progress()
    private(set) var stats: ScanStats?
    private(set) var volume = VolumeInfo.startupDisk()
    private(set) var scanPath = "/"
    private(set) var hasFullDiskAccess = AppModel.probeFullDiskAccess()

    // Basket and Trash
    private(set) var basket: [FileNode] = []
    private(set) var isTrashing = false
    private(set) var history: [TrashRecord] = []
    private(set) var trashStatus: TrashBin.Status?
    var showReview = false
    var outcomes: [TrashOutcome] = []
    var showOutcomes = false
    var confirmEmptyTrash = false
    /// Text for a plain alert: an error or the result of an action.
    var errorMessage: String?

    // Cleanup
    private(set) var cleanupGroups: [CleanupGroup] = []
    var cleanupSelection = Set<String>()
    var confirmCleanup = false

    // Personal folders
    var userFolder: UserFolder = .desktop
    private(set) var folderRoots: [UserFolder: FileNode] = [:]
    private(set) var folderCloudOnly: [UserFolder: Int] = [:]
    private(set) var folderUnreadable: Set<UserFolder> = []
    private(set) var loadingFolders: Set<UserFolder> = []
    var previewURL: URL?

    // Apps
    private(set) var apps: [InstalledApp] = []
    private(set) var runningBundleIDs = Set<String>()
    var uninstallTarget: InstalledApp?
    private(set) var leftovers: [AppLeftover] = []
    var leftoverSelection = Set<String>()

    // Large files and duplicates
    private(set) var largeFiles: [FileNode] = []
    private(set) var spaceHogs: [SpaceHog] = []
    private(set) var duplicateState: DuplicateState = .idle
    private(set) var duplicateGroups: [DuplicateGroup] = []
    private(set) var duplicateProgress = 0.0
    var confirmCloneAll = false
    private(set) var isCloning = false

    // Comparison with earlier scans of the same folder
    private(set) var earlierScans: [ScanHistoryStore.Entry] = []
    private(set) var comparisonBase: ScanHistoryStore.Entry?
    private(set) var comparison: ScanComparison?

    let classifier = SafetyClassifier()

    @ObservationIgnored private var scanner: DiskScanner?
    @ObservationIgnored private var duplicateFinder: DuplicateFinder?
    @ObservationIgnored private var installedBundleIDs: Set<String>?
    @ObservationIgnored private var basketIDs = Set<ObjectIdentifier>()
    @ObservationIgnored private var currentSnapshot: ScanSnapshot?
    @ObservationIgnored private var lastScanIsRecorded = false
    @ObservationIgnored private var isDemo = false
    @ObservationIgnored private let scanHistory = AppModel.makeScanHistory()
    @ObservationIgnored private var layoutKey: LayoutKey?
    @ObservationIgnored private var layoutCells: [DisplayCell] = []

    private struct LayoutKey: Equatable {
        let folder: ObjectIdentifier
        let size: CGSize
        let revision: Int
    }

    // MARK: - Scanning

    func scan(_ path: String) {
        scanner?.cancel()
        duplicateFinder?.cancel()
        let scanner = DiskScanner()
        self.scanner = scanner
        isDemo = false
        scanPath = path
        progress = DiskScanner.Progress()
        phase = .scanning

        Task {
            let poll = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(120))
                    self.progress = scanner.progress
                }
            }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try scanner.scan(path) }
            }.value
            poll.cancel()
            guard self.scanner === scanner else { return }
            self.scanner = nil

            switch result {
            case .success(let scan):
                finish(scan)
            case .failure(let error):
                if (error as? ScanError) != .cancelled {
                    errorMessage = L("The folder could not be scanned: %@", path)
                }
                phase = root == nil ? .welcome : .ready
            }
            volume = currentVolume()
            hasFullDiskAccess = AppModel.probeFullDiskAccess()
        }
    }

    /// Shows a finished scan: resets everything derived from the old one.
    private func finish(_ scan: ScanResult) {
        root = scan.root
        folder = scan.root
        stats = scan.stats
        selection = nil
        clearHover()
        basket = []
        basketIDs = []
        history = []
        folderRoots = [:]
        folderUnreadable = []
        duplicateGroups = []
        duplicateState = .idle
        installedBundleIDs = nil
        revision += 1
        phase = .ready
        mode = .overview
        volume = currentVolume()
        refreshDerived(resetSelection: true)
        refreshTrash()
        if !isDemo { loadInstalledBundleIDs() }
        recordScan(scan.root)
        if mode == .folders { loadFolder(userFolder) }
    }

    /// The startup disk, or one that fits the made-up disk of the demo.
    private func currentVolume() -> VolumeInfo? {
        guard isDemo, let root else { return VolumeInfo.startupDisk() }
        let capacity: Int64 = 494_384_795_648
        return VolumeInfo(total: capacity, available: max(0, capacity - root.size - 9_400_000_000))
    }

    /// Testing aid (`--demo`): a made-up disk, built in memory, so pictures
    /// of the app show nothing of the Mac they were taken on.
    func loadDemo() {
        scanner?.cancel()
        isDemo = true
        scanPath = "/"
        let scan = DemoDisk.scan()
        var groups: [(name: String, bytes: Int64)] = []
        func collect(_ node: FileNode, path: String, depth: Int) {
            let folders = node.children.filter(\.isDirectory)
            if depth == 4 || folders.isEmpty {
                groups.append((path, node.size))
                return
            }
            let own = node.size - folders.reduce(0) { $0 + $1.size }
            if own > 0, depth > 0 { groups.append((path, own)) }
            for child in folders {
                collect(child, path: path.isEmpty ? child.name : path + "/" + child.name, depth: depth + 1)
            }
        }
        collect(scan.root, path: "", depth: 0)
        let capacity: Int64 = 494_384_795_648
        volume = VolumeInfo(total: capacity, available: max(0, capacity - scan.root.size - 9_400_000_000))
        progress = DiskScanner.Progress()
        phase = .scanning
        Task {
            // Play the scan: folders fill at different speeds, as on a real disk.
            let steps = 40
            for step in 1...steps {
                let done = Double(step) / Double(steps)
                var total: Int64 = 0
                let folders = groups.enumerated().map { index, group -> DiskScanner.Progress.Folder in
                    let speed = 1 + Double((index * 7) % 5) * 0.45
                    let bytes = Int64(Double(group.bytes) * min(1, done * speed))
                    total += bytes
                    return DiskScanner.Progress.Folder(name: group.name, bytes: bytes)
                }
                progress = DiskScanner.Progress(
                    files: Int(Double(scan.stats.files) * done), bytes: total,
                    currentPath: "/" + groups[(step * 3) % groups.count].name,
                    folders: folders.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes })
                try? await Task.sleep(for: .milliseconds(150))
            }
            finish(scan)
        }
    }

    func cancelScan() {
        scanner?.cancel()
    }

    func rescan() {
        if isDemo { return loadDemo() }
        scan(scanPath)
    }

    func chooseFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Scan")
        if panel.runModal() == .OK, let url = panel.url {
            scan(url.path)
        }
    }

    // MARK: - Scan history

    /// Saves the sizes of this scan and compares them with the scan before.
    private func recordScan(_ scanned: FileNode) {
        // The made-up disk must not mix with the history of the real one.
        if isDemo, !CommandLine.arguments.contains("--history-dir") {
            currentSnapshot = nil
            earlierScans = []
            comparisonBase = nil
            comparison = nil
            return
        }
        let snapshot = ScanSnapshot.capture(
            root: scanned, freeBytes: currentVolume()?.available,
            fullDiskAccess: AppModel.probeFullDiskAccess())
        let store = scanHistory
        currentSnapshot = snapshot
        earlierScans = []
        comparisonBase = nil
        comparison = nil
        lastScanIsRecorded = !isDemo && !CommandLine.arguments.contains("--history-dir")
        if lastScanIsRecorded {
            UserDefaults.standard.set(snapshot.date.timeIntervalSince1970, forKey: SettingsKey.lastScanDate)
        }
        Task {
            let (earlier, previous) = await Task.detached { () -> ([ScanHistoryStore.Entry], ScanSnapshot?) in
                let previous = store.entries(forRoot: snapshot.rootPath).first.flatMap { store.load($0) }
                let saved = try? store.save(snapshot)
                return (store.entries(forRoot: snapshot.rootPath).filter { $0.url != saved?.url }, previous)
            }.value
            guard root === scanned else { return }
            earlierScans = earlier
            if let previous {
                comparisonBase = earlier.first
                comparison = ScanComparison(previous: previous, current: snapshot)
            }
        }
    }

    /// Compares the current scan with another of the earlier ones.
    func compare(with entry: ScanHistoryStore.Entry) {
        guard let snapshot = currentSnapshot, entry != comparisonBase else { return }
        let store = scanHistory
        Task {
            guard let previous = await Task.detached(operation: { store.load(entry) }).value,
                currentSnapshot == snapshot
            else { return }
            comparisonBase = entry
            comparison = ScanComparison(previous: previous, current: snapshot)
        }
    }

    /// `--history-dir <path>` keeps test scans out of the real history.
    private static func makeScanHistory() -> ScanHistoryStore {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--history-dir"), flag + 1 < arguments.count {
            return ScanHistoryStore(directory: URL(fileURLWithPath: arguments[flag + 1], isDirectory: true))
        }
        return .standard()
    }

    /// Everything computed from the trees: recomputed after each change.
    private func refreshDerived(resetSelection: Bool) {
        refreshCleanup(resetSelection: resetSelection)
        if let root {
            largeFiles = LargeFileFinder.find(in: root, classifier: classifier)
            spaceHogs = Advisor.spaceHogs(in: root, classifier: classifier)
        } else {
            largeFiles = []
            spaceHogs = []
        }
        duplicateGroups = duplicateGroups.compactMap { group in
            var group = group
            group.files.removeAll { $0.parent == nil }
            return group.files.count > 1 ? group : nil
        }
        refreshApps()
        if lastScanIsRecorded {
            // What the menu bar item and the low-space alert quote.
            UserDefaults.standard.set(Double(cleanupRegenerableBytes), forKey: SettingsKey.lastScanRegenerable)
        }
    }

    // MARK: - Navigation

    func enter(_ node: FileNode) {
        guard node.isDirectory, !node.children.isEmpty || node.looseCount > 0 else { return }
        folder = node
        clearHover()
    }

    func goUp() {
        if let parent = folder?.parent {
            folder = parent
            clearHover()
        }
    }

    func setHover(_ node: FileNode?, rect: CGRect?) {
        if hovered !== node || hoveredRect != rect {
            hovered = node
            hoveredRect = rect
        }
    }

    func clearHover() {
        setHover(nil, rect: nil)
    }

    func reveal(_ node: FileNode) {
        reveal(path: node.path)
    }

    func reveal(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Shows the item on the map, opening the folder that contains it.
    func showOnMap(_ node: FileNode) {
        showOnMap(path: node.path)
    }

    func showOnMap(path: String) {
        guard let root, let target = root.descendant(atPath: path) ?? root.descendant(atPath: (path as NSString).deletingLastPathComponent) else { return }
        folder = target.isDirectory && target.path != path ? target : (target.parent ?? root)
        selection = target.path == path ? target : nil
        clearHover()
        mode = .map
    }

    // MARK: - Layout

    /// Treemap of the current folder for a view of the given size. Cached
    /// until the folder, the size or the tree changes.
    func cells(for size: CGSize) -> [DisplayCell] {
        guard let folder, size.width > 0, size.height > 0 else { return [] }
        let key = LayoutKey(folder: ObjectIdentifier(folder), size: size, revision: revision)
        if key == layoutKey { return layoutCells }

        let cells = Treemap.layout(root: folder, in: CGRect(origin: .zero, size: size))
        var verdicts: [ObjectIdentifier: SafetyVerdict] = [:]
        layoutCells = cells.map { cell in
            let verdict: SafetyVerdict
            if cell.kind == .looseFiles {
                // The small files inside a folder, not the folder itself.
                verdict = classifier.classify(cell.node.path + "/-")
            } else if let inherited = cell.node.parent.flatMap({ verdicts[ObjectIdentifier($0)] }),
                inherited.level == .safe || inherited.reason == .system
            {
                verdict = inherited
            } else {
                verdict = classifier.classify(cell.node.path)
            }
            if cell.kind == .container {
                verdicts[ObjectIdentifier(cell.node)] = verdict
            }
            var hasher = Hasher()
            hasher.combine(cell.node.name)
            let shade = Double(UInt(bitPattern: hasher.finalize()) % 100) / 100
            return DisplayCell(cell: cell, verdict: verdict, shade: shade)
        }
        layoutKey = key
        return layoutCells
    }

    /// The deepest laid-out cell under a point of the treemap.
    func cell(at point: CGPoint) -> DisplayCell? {
        layoutCells.last { $0.cell.rect.contains(point) }
    }

    /// The top-level cell under a point: what a double-click opens.
    func topLevelCell(at point: CGPoint) -> DisplayCell? {
        layoutCells.first { $0.cell.depth == 1 && $0.cell.rect.contains(point) }
    }

    // MARK: - Basket

    var basketBytes: Int64 {
        basket.reduce(0) { $0 + $1.size }
    }

    func verdict(for node: FileNode) -> SafetyVerdict {
        classifier.classify(node.path)
    }

    /// Whether the item may be put in the basket at all.
    func canRemove(_ node: FileNode) -> Bool {
        // Removing a cloud-only file would delete it from iCloud on every
        // device without freeing any space here.
        guard node.parent != nil, !node.isCloudOnly else { return false }
        let path = node.path
        return classifier.classify(path).level != .protected && !classifier.containsEssential(path)
    }

    func isInBasket(_ node: FileNode) -> Bool {
        guard !basketIDs.isEmpty else { return false }
        var cursor: FileNode? = node
        while let current = cursor {
            if basketIDs.contains(ObjectIdentifier(current)) { return true }
            cursor = current.parent
        }
        return false
    }

    func addToBasket(_ node: FileNode) {
        addToBasket([node])
    }

    func addToBasket(_ nodes: [FileNode]) {
        var changed = false
        for node in nodes where canRemove(node) && !isInBasket(node) {
            basket.removeAll { $0.isDescendant(of: node) }
            basket.append(node)
            basketIDs.insert(ObjectIdentifier(node))
            changed = true
        }
        guard changed else { return }
        basket.sort { $0.size > $1.size }
        syncBasket()
    }

    func removeFromBasket(_ node: FileNode) {
        removeFromBasket([node])
    }

    func removeFromBasket(_ nodes: [FileNode]) {
        let ids = Set(nodes.map { ObjectIdentifier($0) })
        basket.removeAll { ids.contains(ObjectIdentifier($0)) }
        syncBasket()
    }

    func toggleBasket(_ node: FileNode) {
        if basketIDs.contains(ObjectIdentifier(node)) {
            removeFromBasket(node)
        } else {
            addToBasket(node)
        }
    }

    func clearBasket() {
        basket = []
        syncBasket()
    }

    private func syncBasket() {
        basketIDs = Set(basket.map { ObjectIdentifier($0) })
        revision += 1
    }

    // MARK: - Trash

    /// Moves everything in the basket to the Trash and updates the trees.
    func trashBasket() {
        trash(basket.map { TrashTarget(node: $0) })
    }

    /// Moves the selected cleanup items to the Trash.
    func trashCleanupSelection() {
        trash(selectedCleanupItems.map { TrashTarget(node: $0.node) })
    }

    private func trash(_ requested: [TrashTarget]) {
        guard !requested.isEmpty, !isTrashing else { return }
        // An item inside another selected item goes with it.
        let paths = Set(requested.map(\.path))
        let targets = requested.filter { target in
            var parent = (target.path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if paths.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
        let trasher = Trasher(classifier: classifier, scanRoot: "/")
        let targetPaths = targets.map(\.path)
        isTrashing = true

        Task {
            let results = await Task.detached(priority: .userInitiated) { trasher.trash(targetPaths) }.value
            for (target, outcome) in zip(targets, results) {
                guard case .trashed(let destination) = outcome.result else { continue }
                // The same item can be on the map and in a personal-folder tree.
                var nodes: [FileNode] = []
                for tree in liveTrees {
                    if let node = tree.descendant(atPath: target.path), !nodes.contains(where: { $0 === node }) {
                        nodes.append(node)
                    }
                }
                if let node = target.node, node.parent != nil, !nodes.contains(where: { $0 === node }) {
                    nodes.append(node)
                }
                var placements: [(node: FileNode, parent: FileNode)] = []
                for node in nodes {
                    if let parent = node.parent {
                        placements.append((node, parent))
                        node.detach()
                    }
                }
                if let destination {
                    history.insert(
                        TrashRecord(
                            name: target.name, size: target.size, originalPath: target.path,
                            trashURL: destination, placements: placements),
                        at: 0)
                }
            }
            if let root {
                if let current = folder, current !== root, !current.isDescendant(of: root) {
                    folder = root
                }
                if let selected = selection, selected !== root, !selected.isDescendant(of: root) {
                    selection = nil
                }
            }
            clearHover()
            basket.removeAll { !isLive($0) }
            syncBasket()
            refreshDerived(resetSelection: false)
            refreshTrash()
            volume = currentVolume()
            outcomes = results
            isTrashing = false
            showReview = false
            uninstallTarget = nil
            showOutcomes = true
        }
    }

    private var liveTrees: [FileNode] {
        (root.map { [$0] } ?? []) + Array(folderRoots.values)
    }

    /// Whether the node is still part of one of the trees on screen.
    private func isLive(_ node: FileNode) -> Bool {
        var top = node
        while let parent = top.parent { top = parent }
        return liveTrees.contains { $0 === top }
    }

    private func refreshTrash() {
        Task {
            trashStatus = await Task.detached { TrashBin().status() }.value
        }
    }

    /// Puts a trashed item back where it was and restores it in the trees.
    func putBack(_ record: TrashRecord) {
        do {
            try Trasher.putBack(from: record.trashURL, to: record.originalPath)
        } catch Trasher.PutBackError.destinationExists {
            errorMessage = L("Something else is now at the original location: %@", record.originalPath)
            return
        } catch {
            errorMessage = L("The item could not be put back: %@", record.originalPath)
            history.removeAll { $0.id == record.id }
            return
        }
        history.removeAll { $0.id == record.id }
        for placement in record.placements where isLive(placement.parent) {
            placement.node.attach(to: placement.parent)
        }
        revision += 1
        refreshDerived(resetSelection: false)
        refreshTrash()
    }

    /// Permanently deletes everything in the Trash.
    func emptyTrash() {
        guard !isTrashing else { return }
        isTrashing = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { TrashBin().empty() }.value
            history = []
            if let node = root?.descendant(atPath: NSHomeDirectory() + "/.Trash") {
                if let selected = selection, selected.isDescendant(of: node) { selection = nil }
                if let current = folder, current.isDescendant(of: node) { folder = node }
                node.removeAllContents()
            }
            clearHover()
            revision += 1
            isTrashing = false
            if !result.failed.isEmpty {
                errorMessage = L("%@ items in the Trash could not be deleted.", formatCount(result.failed.count))
            }
            volume = currentVolume()
            refreshTrash()
        }
    }

    func openTrash() {
        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash", isDirectory: true))
    }

    // MARK: - Cleanup

    var selectedCleanupItems: [CleanupItem] {
        cleanupGroups.flatMap(\.items).filter { cleanupSelection.contains($0.id) }
    }

    var cleanupSelectedBytes: Int64 {
        selectedCleanupItems.reduce(0) { $0 + $1.size }
    }

    /// Everything regenerable that was found, selected or not.
    var cleanupRegenerableBytes: Int64 {
        cleanupGroups.filter(\.isRegenerable).reduce(0) { $0 + $1.size }
    }

    func setCleanup(_ items: [CleanupItem], selected: Bool) {
        for item in items {
            if selected {
                cleanupSelection.insert(item.id)
            } else {
                cleanupSelection.remove(item.id)
            }
        }
    }

    /// Recomputes the cleanup list from the tree.
    /// - Parameter resetSelection: select everything regenerable that is not in use.
    private func refreshCleanup(resetSelection: Bool) {
        guard let root else {
            cleanupGroups = []
            cleanupSelection = []
            return
        }
        let running = isDemo ? [] : NSWorkspace.shared.runningApplications.flatMap {
            [$0.bundleIdentifier, $0.localizedName].compactMap { $0 }
        }
        cleanupGroups = CleanupFinder(runningApps: Set(running))
            .find(in: root, installedBundleIDs: installedBundleIDs)
        if resetSelection {
            cleanupSelection = Set(
                cleanupGroups.filter(\.isRegenerable).flatMap(\.items).filter { !$0.inUse }.map(\.id))
        } else {
            cleanupSelection.formIntersection(cleanupGroups.flatMap(\.items).map(\.id))
        }
    }

    /// Asks Spotlight for every installed app, which the orphan search needs.
    private func loadInstalledBundleIDs() {
        let scanned = root
        Task {
            let identifiers = await Task.detached { AppCatalog.spotlightBundleIDs() }.value
            guard root === scanned, let identifiers else { return }
            installedBundleIDs = identifiers
            refreshCleanup(resetSelection: false)
        }
    }

    // MARK: - Personal folders

    /// Scans one of the personal folders in full detail (every file).
    func loadFolder(_ which: UserFolder, force: Bool = false) {
        guard force || folderRoots[which] == nil, !loadingFolders.contains(which) else { return }
        loadingFolders.insert(which)
        let path = which.path
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> ScanResult? in
                var options = DiskScanner.Options()
                options.largeFileThreshold = 0
                return try? DiskScanner(options: options).scan(path)
            }.value
            loadingFolders.remove(which)
            if let result, !result.root.isInaccessible {
                folderRoots[which] = result.root
                folderCloudOnly[which] = result.stats.skippedCloud
                folderUnreadable.remove(which)
            } else {
                folderRoots[which] = nil
                folderUnreadable.insert(which)
            }
            revision += 1
        }
    }

    // MARK: - Apps

    private func refreshApps() {
        // The apps on this Mac are not part of the made-up disk.
        guard !isDemo else { return apps = [] }
        let scanned = root
        runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        Task {
            let found = await Task.detached { AppCatalog().apps(in: scanned) }.value
            guard root === scanned else { return }
            apps = found
        }
    }

    func isRunning(_ app: InstalledApp) -> Bool {
        runningBundleIDs.contains(app.bundleID)
    }

    /// Opens the uninstall sheet for an app, with everything it left in the Library.
    func beginUninstall(_ app: InstalledApp) {
        runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        leftovers = AppCatalog().leftovers(for: app, otherBundleIDs: apps.map(\.bundleID), root: root)
        leftoverSelection = Set(leftovers.map(\.id))
        uninstallTarget = app
    }

    func uninstallBytes(_ app: InstalledApp) -> Int64 {
        app.size + leftovers.filter { leftoverSelection.contains($0.id) }.reduce(0) { $0 + $1.size }
    }

    func confirmUninstall(_ app: InstalledApp) {
        var targets = [TrashTarget(path: app.path, size: app.size, node: root?.descendant(atPath: app.path))]
        for leftover in leftovers where leftoverSelection.contains(leftover.id) {
            targets.append(
                TrashTarget(path: leftover.path, size: leftover.size, node: root?.descendant(atPath: leftover.path)))
        }
        trash(targets)
    }

    // MARK: - Duplicates

    var duplicateWastedBytes: Int64 {
        duplicateGroups.reduce(0) { $0 + $1.wasted }
    }

    func findDuplicates() {
        guard let root, duplicateState != .searching else { return }
        let finder = DuplicateFinder(classifier: classifier)
        duplicateFinder = finder
        duplicateState = .searching
        duplicateProgress = 0
        Task {
            let poll = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    self.duplicateProgress = finder.progress.fraction
                }
            }
            let groups = await Task.detached(priority: .userInitiated) { finder.find(in: root) }.value
            poll.cancel()
            guard duplicateFinder === finder, self.root === root else { return }
            duplicateFinder = nil
            duplicateGroups = groups.compactMap { group in
                var group = group
                group.files.removeAll { $0.parent == nil }
                return group.files.count > 1 ? group : nil
            }
            duplicateState = .done
        }
    }

    func cancelDuplicateSearch() {
        duplicateFinder?.cancel()
        duplicateFinder = nil
        duplicateState = .idle
    }

    /// Replaces the extra copies of the given groups with clones of the
    /// first copy: every file stays, the storage is shared.
    func mergeAsClones(_ groups: [DuplicateGroup]) {
        guard !isCloning, !groups.isEmpty else { return }
        isCloning = true
        let work = groups.map { group in
            (original: group.files[0].path, copies: group.files.dropFirst().map { (node: $0, path: $0.path) })
        }
        Task {
            let merged = await Task.detached(priority: .userInitiated) { () -> [FileNode] in
                var done: [FileNode] = []
                for item in work {
                    for copy in item.copies {
                        if (try? Deduplicator.replaceWithClone(original: item.original, duplicate: copy.path)) != nil {
                            done.append(copy.node)
                        }
                    }
                }
                return done
            }.value
            let attempted = work.reduce(0) { $0 + $1.copies.count }
            let saved = merged.reduce(Int64(0)) { $0 + $1.size }
            for node in merged {
                node.markAsShared()
            }
            basket.removeAll { !isLive($0) }
            syncBasket()
            refreshDerived(resetSelection: false)
            volume = currentVolume()
            isCloning = false
            if merged.count == attempted {
                errorMessage = L("%@ freed. %@ copies now share their storage; every file is still in its place.", formatBytes(saved), formatCount(merged.count))
            } else {
                errorMessage = L("%@ freed by %@ copies. %@ could not be merged (changed, compressed or on another volume) and were left untouched.", formatBytes(saved), formatCount(merged.count), formatCount(attempted - merged.count))
            }
        }
    }

    // MARK: - Full Disk Access

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Listing a folder that macOS only opens to apps with Full Disk Access.
    private static func probeFullDiskAccess() -> Bool {
        let protected = NSHomeDirectory() + "/Library/Safari"
        guard FileManager.default.fileExists(atPath: protected) else { return true }
        return (try? FileManager.default.contentsOfDirectory(atPath: protected)) != nil
    }
}
