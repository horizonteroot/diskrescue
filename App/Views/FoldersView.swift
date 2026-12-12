import DiskCore
import SwiftUI

/// Review tool for the personal folders that pile up clutter: Desktop,
/// Documents and Downloads. Shows every file, however small, by type and by
/// age, with shortcuts to the usual suspects.
struct FoldersView: View {
    @Environment(AppModel.self) private var model

    enum Shortcut: String, CaseIterable, Identifiable {
        case screenshots
        case installers
        case extractedArchives
        case emptyFolders
        case large
        case old

        var id: String { rawValue }
    }

    enum Scope: Hashable {
        case topLevel
        case allFiles
    }

    enum Order: Hashable {
        case size
        case oldest
        case newest
        case name
    }

    @State private var category: FileCategory?
    @State private var age: AgeBucket?
    @State private var shortcut: Shortcut?
    @State private var scope: Scope = .topLevel
    @State private var order: Order = .size
    @State private var search = ""
    @State private var highlighted: FileNode?

    @State private var items: [FileNode] = []
    @State private var summary = FolderSummary()
    @State private var shortcutItems: [Shortcut: [FileNode]] = [:]
    @State private var rows: [FileNode] = []

    private static let rowLimit = 600

    var body: some View {
        @Bindable var model = model
        let which = model.userFolder
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Picker("", selection: $model.userFolder) {
                    ForEach(UserFolder.allCases) { folder in
                        Text(verbatim: folder.title).tag(folder)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if model.folderRoots[which] != nil {
                    Text(verbatim: L("%@ in %@ files", formatBytes(summary.total.bytes), formatCount(summary.total.count)))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                }
                Spacer()
                if model.loadingFolders.contains(which) {
                    ProgressView().controlSize(.small)
                }
                Button {
                    model.loadFolder(which, force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Rescan")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            Divider()

            if model.folderUnreadable.contains(which) {
                unreadable
            } else if model.folderRoots[which] == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content(which)
            }
        }
        .task(id: which) {
            resetFilters()
            model.loadFolder(which)
        }
        .task(id: DataKey(folder: which, revision: model.revision)) {
            recompute(which)
        }
        .onChange(of: FilterKey(category: category, age: age, shortcut: shortcut, scope: scope, order: order, search: search)) {
            refilter(which)
        }
    }

    private struct DataKey: Hashable {
        let folder: UserFolder
        let revision: Int
    }

    private struct FilterKey: Equatable {
        let category: FileCategory?
        let age: AgeBucket?
        let shortcut: Shortcut?
        let scope: Scope
        let order: Order
        let search: String
    }

    private var unreadable: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("macOS did not let DiskRescue read this folder.")
                .font(.headline)
            Text("Allow it when macOS asks, or turn on Full Disk Access, then press the reload button.")
                .foregroundStyle(.secondary)
            Button("Turn On Full Disk Access…") { model.openFullDiskAccessSettings() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func content(_ which: UserFolder) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let cloudFiles = items.filter(\.isCloudOnly).count
                let cloudFolders = model.folderCloudOnly[which] ?? 0
                if cloudFiles > 0 || cloudFolders > 0 {
                    Label(
                        L("%@ files and %@ folders are only in iCloud. They take no space on this Mac, so they cannot be selected here, and previews are off for them so nothing gets downloaded.", formatCount(cloudFiles), formatCount(cloudFolders)),
                        systemImage: "icloud"
                    )
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MapCategory.userFiles.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                }
                if summary.total.count == 0 {
                    Text("This folder is empty.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                } else {
                    typeCard
                    HStack(alignment: .top, spacing: 14) {
                        ageCard
                        shortcutCard
                    }
                    listCard(which)
                }
            }
            .padding(16)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Cards

    private var typeCard: some View {
        let present = FileCategory.allCases.filter { (summary.categories[$0]?.bytes ?? 0) > 0 || (summary.categories[$0]?.count ?? 0) > 0 }
            .sorted { (summary.categories[$0]?.bytes ?? 0) > (summary.categories[$1]?.bytes ?? 0) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("By type")
                .font(.headline)
            GeometryReader { geometry in
                HStack(spacing: 1) {
                    ForEach(present, id: \.self) { item in
                        let fraction = CGFloat(summary.categories[item]?.bytes ?? 0) / CGFloat(max(1, summary.total.bytes))
                        Rectangle()
                            .fill(item.color.opacity(category == nil || category == item ? 1 : 0.25))
                            .frame(width: max(2, (geometry.size.width - CGFloat(present.count)) * fraction))
                            .onTapGesture { toggle(item) }
                            .help(item.title)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .frame(height: 22)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(present, id: \.self) { item in
                    let tally = summary.categories[item] ?? .init()
                    Chip(
                        color: item.color, title: item.title,
                        detail: L("%@ · %@", formatBytes(tally.bytes), formatCount(tally.count)),
                        isOn: category == item
                    ) { toggle(item) }
                }
            }
        }
        .padding(14)
        .card()
    }

    private var ageCard: some View {
        let largest = AgeBucket.allCases.map { summary.ages[$0]?.bytes ?? 0 }.max() ?? 1
        return VStack(alignment: .leading, spacing: 8) {
            Text("By last change")
                .font(.headline)
            ForEach(AgeBucket.allCases, id: \.self) { bucket in
                let tally = summary.ages[bucket] ?? .init()
                Button {
                    age = age == bucket ? nil : bucket
                    shortcut = nil
                } label: {
                    HStack(spacing: 8) {
                        Text(verbatim: bucket.title)
                            .frame(width: 130, alignment: .leading)
                        GeometryReader { geometry in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(bucket.color)
                                .frame(width: max(2, geometry.size.width * CGFloat(tally.bytes) / CGFloat(max(1, largest))))
                        }
                        .frame(height: 12)
                        Text(verbatim: formatBytes(tally.bytes))
                            .monospacedDigit()
                            .frame(width: 76, alignment: .trailing)
                        Text(verbatim: formatCount(tally.count))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 54, alignment: .trailing)
                    }
                    .font(.callout)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(age == bucket ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(tally.count == 0)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var shortcutCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Usual suspects")
                .font(.headline)
            let available = Shortcut.allCases.filter { !(shortcutItems[$0] ?? []).isEmpty }
            if available.isEmpty {
                Text("Nothing stands out here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(available) { item in
                let nodes = shortcutItems[item] ?? []
                Button {
                    shortcut = shortcut == item ? nil : item
                    category = nil
                    age = nil
                    if shortcut != nil { scope = .allFiles }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: item.symbol)
                            .frame(width: 20)
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: item.title)
                            Text(verbatim: item.hint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(verbatim: L("%@ · %@", formatBytes(nodes.reduce(0) { $0 + $1.size }), formatCount(nodes.count)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(shortcut == item ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func listCard(_ which: UserFolder) -> some View {
        let shown = Array(rows.prefix(Self.rowLimit))
        let shownBytes = rows.reduce(Int64(0)) { $0 + $1.size }
        let allInBasket = !shown.isEmpty && shown.allSatisfy { model.isInBasket($0) || !model.canRemove($0) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $scope) {
                    Text("Items in the folder").tag(Scope.topLevel)
                    Text("All files inside").tag(Scope.allFiles)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Picker("", selection: $order) {
                    Text("Largest first").tag(Order.size)
                    Text("Oldest first").tag(Order.oldest)
                    Text("Newest first").tag(Order.newest)
                    Text("By name").tag(Order.name)
                }
                .labelsHidden()
                .fixedSize()
                TextField(L("Search by name"), text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                Spacer()
                Text(verbatim: L("%@ · %@", formatBytes(shownBytes), formatCount(rows.count)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if category != nil || age != nil || shortcut != nil || !search.isEmpty {
                    Button("Clear Filters") { resetFilters() }
                }
                Button(allInBasket ? L("Deselect Shown") : L("Select Shown")) {
                    if allInBasket {
                        model.removeFromBasket(shown)
                    } else {
                        model.addToBasket(shown)
                    }
                }
                .disabled(shown.isEmpty)
            }
            .padding(10)
            Divider()
            if rows.isEmpty {
                Text("Nothing matches these filters.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
            LazyVStack(spacing: 0) {
                ForEach(shown) { node in
                    FileRow(node: node, basePath: which.path, isSelected: highlighted === node)
                        .onTapGesture(count: 2) { if !node.isCloudOnly { model.previewURL = node.url } }
                        .onTapGesture { highlighted = node }
                }
            }
            if rows.count > Self.rowLimit {
                Text(verbatim: L("%@ more not listed. Narrow the filters to see them.", formatCount(rows.count - Self.rowLimit)))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(10)
            }
        }
        .card()
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            guard let highlighted, !highlighted.isCloudOnly else { return .ignored }
            model.previewURL = highlighted.url
            return .handled
        }
    }

    // MARK: - Data

    private func toggle(_ item: FileCategory) {
        category = category == item ? nil : item
        shortcut = nil
    }

    private func resetFilters() {
        category = nil
        age = nil
        shortcut = nil
        search = ""
        scope = .topLevel
        highlighted = nil
    }

    private func recompute(_ which: UserFolder) {
        guard let root = model.folderRoots[which] else {
            items = []
            summary = FolderSummary()
            shortcutItems = [:]
            rows = []
            return
        }
        items = FolderInsights.items(in: root)
        summary = FolderInsights.summarize(items)
        let twoYears = Int64(Date().timeIntervalSince1970) - 730 * 86_400
        shortcutItems = [
            .screenshots: items.filter { FolderInsights.category(ofName: $0.name) == .screenshots },
            .installers: items.filter { FolderInsights.category(ofName: $0.name) == .installers },
            .extractedArchives: FolderInsights.extractedArchives(in: root),
            .emptyFolders: FolderInsights.emptyFolders(in: root),
            .large: items.filter { $0.size >= 100 << 20 },
            .old: items.filter { $0.modified < twoYears },
        ]
        if let highlighted, highlighted.parent == nil { self.highlighted = nil }
        refilter(which)
    }

    private func refilter(_ which: UserFolder) {
        guard let root = model.folderRoots[which] else { return }
        var result: [FileNode]
        if let shortcut {
            result = shortcutItems[shortcut] ?? []
        } else if scope == .topLevel && category == nil && age == nil {
            result = root.children.filter { $0.name != ".DS_Store" && $0.name != ".localized" }
        } else {
            result = items
            if scope == .topLevel {
                // With a filter on, "items in the folder" means files directly in it.
                result = result.filter { $0.parent === root }
            }
        }
        if let category {
            result = result.filter { FolderInsights.category(ofName: $0.name) == category }
        }
        if let age {
            result = result.filter { FolderInsights.ageBucket(modified: $0.modified) == age }
        }
        if !search.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(search) }
        }
        switch order {
        case .size: result.sort { $0.size > $1.size }
        case .oldest: result.sort { $0.modified < $1.modified }
        case .newest: result.sort { $0.modified > $1.modified }
        case .name: result.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        rows = result
    }
}

private struct Chip: View {
    let color: Color
    let title: String
    let detail: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(color)
                    .frame(width: 12, height: 12)
                Text(verbatim: title)
                Spacer(minLength: 4)
                Text(verbatim: detail)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isOn ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension UserFolder {
    var title: String {
        switch self {
        case .desktop: return L("Desktop")
        case .documents: return L("Documents")
        case .downloads: return L("Downloads")
        }
    }
}

extension FileCategory {
    var title: String {
        switch self {
        case .screenshots: return L("Screenshots")
        case .images: return L("Images")
        case .videos: return L("Videos")
        case .audio: return L("Audio")
        case .documents: return L("Documents")
        case .archives: return L("Archives")
        case .installers: return L("Installers")
        case .apps: return L("Apps")
        case .code: return L("Code")
        case .other: return L("Other")
        }
    }

    var color: Color {
        switch self {
        case .screenshots: return Color(red: 0.95, green: 0.45, blue: 0.55)
        case .images: return Color(red: 0.93, green: 0.62, blue: 0.20)
        case .videos: return Color(red: 0.64, green: 0.46, blue: 0.86)
        case .audio: return Color(red: 0.20, green: 0.72, blue: 0.78)
        case .documents: return Color(red: 0.27, green: 0.55, blue: 0.90)
        case .archives: return Color(red: 0.60, green: 0.45, blue: 0.30)
        case .installers: return Color(red: 0.86, green: 0.34, blue: 0.28)
        case .apps: return Color(red: 0.45, green: 0.50, blue: 0.85)
        case .code: return Color(red: 0.24, green: 0.68, blue: 0.42)
        case .other: return Color(red: 0.52, green: 0.55, blue: 0.60)
        }
    }
}

extension AgeBucket {
    var title: String {
        switch self {
        case .lastMonth: return L("Last 30 days")
        case .lastSixMonths: return L("1 to 6 months")
        case .lastYear: return L("6 to 12 months")
        case .lastTwoYears: return L("1 to 2 years")
        case .older: return L("Over 2 years")
        }
    }

    /// Cooler and greyer the longer the files have been untouched.
    var color: Color {
        switch self {
        case .lastMonth: return Color(red: 0.24, green: 0.68, blue: 0.42)
        case .lastSixMonths: return Color(red: 0.45, green: 0.70, blue: 0.35)
        case .lastYear: return Color(red: 0.85, green: 0.70, blue: 0.25)
        case .lastTwoYears: return Color(red: 0.93, green: 0.55, blue: 0.20)
        case .older: return Color(red: 0.80, green: 0.35, blue: 0.28)
        }
    }
}

extension FoldersView.Shortcut {
    var title: String {
        switch self {
        case .screenshots: return L("Screenshots and screen recordings")
        case .installers: return L("Installers")
        case .extractedArchives: return L("Archives already extracted")
        case .emptyFolders: return L("Empty folders")
        case .large: return L("Files over 100 MB")
        case .old: return L("Untouched for over 2 years")
        }
    }

    var hint: String {
        switch self {
        case .screenshots: return L("Usually taken once and forgotten")
        case .installers: return L("Not needed once the app is installed")
        case .extractedArchives: return L("A folder with the same name sits next to them")
        case .emptyFolders: return L("Nothing inside")
        case .large: return L("Few files, most of the space")
        case .old: return L("Candidates to archive elsewhere or remove")
        }
    }

    var symbol: String {
        switch self {
        case .screenshots: return "camera.viewfinder"
        case .installers: return "shippingbox"
        case .extractedArchives: return "doc.zipper"
        case .emptyFolders: return "folder.badge.minus"
        case .large: return "scalemass"
        case .old: return "clock.arrow.circlepath"
        }
    }
}
