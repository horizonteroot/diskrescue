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

/// Something moved to the Trash in this session that can still be put back.
struct TrashRecord: Identifiable {
    let id = UUID()
    let node: FileNode
    let parent: FileNode?
    let originalPath: String
    let trashURL: URL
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
        case map
        case cleanup
    }

    var mode: Mode = .map
    private(set) var cleanupGroups: [CleanupGroup] = []
    var cleanupSelection = Set<String>()
    private(set) var history: [TrashRecord] = []
    private(set) var trashStatus: TrashBin.Status?
    var confirmCleanup = false
    var confirmEmptyTrash = false

    var phase: Phase = .welcome
    private(set) var root: FileNode?
    private(set) var folder: FileNode?
    var selection: FileNode?
    private(set) var hovered: FileNode?
    private(set) var hoveredRect: CGRect?
    private(set) var basket: [FileNode] = []
    /// Bumped whenever the tree changes, so views and the layout refresh.
    private(set) var revision = 0
    private(set) var progress = DiskScanner.Progress()
    private(set) var stats: ScanStats?
    private(set) var volume = VolumeInfo.startupDisk()
    private(set) var scanPath = "/"
    private(set) var hasFullDiskAccess = AppModel.probeFullDiskAccess()
    private(set) var isTrashing = false

    var showReview = false
    var outcomes: [TrashOutcome] = []
    var showOutcomes = false
    var errorMessage: String?

    let classifier = SafetyClassifier()

    @ObservationIgnored private var scanner: DiskScanner?
    @ObservationIgnored private var basketIDs = Set<ObjectIdentifier>()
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
        let scanner = DiskScanner()
        self.scanner = scanner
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
                root = scan.root
                folder = scan.root
                stats = scan.stats
                selection = nil
                clearHover()
                basket = []
                basketIDs = []
                history = []
                revision += 1
                phase = .ready
                refreshCleanup(resetSelection: true)
                refreshTrash()
            case .failure(let error):
                if (error as? ScanError) != .cancelled {
                    errorMessage = L("The folder could not be scanned: %@", path)
                }
                phase = root == nil ? .welcome : .ready
            }
            volume = VolumeInfo.startupDisk()
            hasFullDiskAccess = AppModel.probeFullDiskAccess()
        }
    }

    func cancelScan() {
        scanner?.cancel()
    }

    func rescan() {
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
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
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
        guard node !== root else { return false }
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
        guard canRemove(node), !isInBasket(node) else { return }
        basket.removeAll { $0.isDescendant(of: node) }
        basket.append(node)
        basket.sort { $0.size > $1.size }
        syncBasket()
    }

    func removeFromBasket(_ node: FileNode) {
        basket.removeAll { $0 === node }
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

    /// Moves everything in the basket to the Trash and updates the tree.
    func trashBasket() {
        trash(basket)
    }

    /// Moves the selected cleanup items to the Trash.
    func trashCleanupSelection() {
        trash(selectedCleanupItems.map(\.node))
    }

    private func trash(_ nodes: [FileNode]) {
        guard let root, !nodes.isEmpty, !isTrashing else { return }
        let paths = nodes.map(\.path)
        let trasher = Trasher(classifier: classifier, scanRoot: root.name)
        isTrashing = true

        Task {
            let results = await Task.detached(priority: .userInitiated) { trasher.trash(paths) }.value
            for (node, outcome) in zip(nodes, results) {
                guard case .trashed(let destination) = outcome.result else { continue }
                let parent = node.parent
                let originalPath = node.path
                node.detach()
                if let destination {
                    history.insert(
                        TrashRecord(node: node, parent: parent, originalPath: originalPath, trashURL: destination),
                        at: 0)
                }
            }
            if let current = folder, current !== root, !current.isDescendant(of: root) {
                folder = root
            }
            if let selected = selection, selected !== root, !selected.isDescendant(of: root) {
                selection = nil
            }
            clearHover()
            basket.removeAll { $0.parent == nil }
            syncBasket()
            refreshCleanup(resetSelection: false)
            refreshTrash()
            volume = VolumeInfo.startupDisk()
            outcomes = results
            isTrashing = false
            showReview = false
            showOutcomes = true
        }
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
        let running = NSWorkspace.shared.runningApplications.flatMap {
            [$0.bundleIdentifier, $0.localizedName].compactMap { $0 }
        }
        cleanupGroups = CleanupFinder(runningApps: Set(running)).find(in: root)
        if resetSelection {
            cleanupSelection = Set(
                cleanupGroups.filter(\.isRegenerable).flatMap(\.items).filter { !$0.inUse }.map(\.id))
        } else {
            cleanupSelection.formIntersection(cleanupGroups.flatMap(\.items).map(\.id))
        }
    }

    private func refreshTrash() {
        Task {
            trashStatus = await Task.detached { TrashBin().status() }.value
        }
    }

    /// Puts a trashed item back where it was and restores it in the tree.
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
        if let root, let parent = record.parent, parent === root || parent.isDescendant(of: root) {
            record.node.attach(to: parent)
        }
        revision += 1
        refreshCleanup(resetSelection: false)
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
            volume = VolumeInfo.startupDisk()
            refreshTrash()
        }
    }

    func openTrash() {
        NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash", isDirectory: true))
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
