import AppKit
import DiskCore
import Observation
import SwiftUI

/// A treemap cell together with what the views need to draw it.
struct DisplayCell {
    let cell: TreemapCell
    let level: SafetyLevel
    /// 0...1, varies between neighbours so adjacent blocks stay distinguishable.
    let shade: Double
}

@MainActor
@Observable
final class AppModel {
    enum Phase {
        case welcome
        case scanning
        case ready
    }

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
                revision += 1
                phase = .ready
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
            return DisplayCell(cell: cell, level: verdict.level, shade: shade)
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
        guard let root, !basket.isEmpty, !isTrashing else { return }
        let nodes = basket
        let paths = nodes.map(\.path)
        let trasher = Trasher(classifier: classifier, scanRoot: root.name)
        isTrashing = true

        Task {
            let results = await Task.detached(priority: .userInitiated) { trasher.trash(paths) }.value
            var remaining: [FileNode] = []
            for (node, outcome) in zip(nodes, results) {
                if outcome.succeeded {
                    node.detach()
                } else {
                    remaining.append(node)
                }
            }
            if let current = folder, current !== root, !current.isDescendant(of: root) {
                folder = root
            }
            if let selected = selection, selected !== root, !selected.isDescendant(of: root) {
                selection = nil
            }
            clearHover()
            basket = remaining
            syncBasket()
            volume = VolumeInfo.startupDisk()
            outcomes = results
            isTrashing = false
            showReview = false
            showOutcomes = true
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
