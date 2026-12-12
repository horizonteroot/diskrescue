import DiskCore
import SwiftUI

/// Right-hand panel: details of the selected item, then the contents of the
/// current folder sorted by size.
struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = model.revision
        VStack(spacing: 0) {
            if let node = model.selection ?? model.folder {
                DetailCard(node: node)
                Divider()
            }
            if let folder = model.folder {
                FolderList(folder: folder)
            }
            if model.scanPath == "/" {
                Divider()
                AccountingNote()
            }
        }
        .background(.background)
    }
}

private struct DetailCard: View {
    @Environment(AppModel.self) private var model
    let node: FileNode

    var body: some View {
        let verdict = model.verdict(for: node)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: node.path))
                    .resizable()
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: node.parent == nil && node.name == "/" ? L("Whole disk") : node.name)
                        .font(.headline)
                        .lineLimit(2)
                    Text(verbatim: formatBytes(node.size))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                }
            }

            Text(verbatim: node.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)

            HStack(spacing: 14) {
                if node.isDirectory {
                    Label(L("%@ files", formatCount(node.fileCount)), systemImage: "doc.on.doc")
                }
                Label(
                    Date(timeIntervalSince1970: TimeInterval(node.modified)).formatted(date: .abbreviated, time: .omitted),
                    systemImage: "calendar")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                Label(verdict.level.title, systemImage: verdict.level.symbol)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(verdict.level.color)
                Text(verbatim: verdict.reason.explanation)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if node.isInaccessible {
                    Text("macOS did not let DiskRescue read this folder, so its size is incomplete.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(verdict.level.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 8) {
                if model.isInBasket(node) {
                    Button {
                        model.removeFromBasket(node)
                    } label: {
                        Label("Remove from Basket", systemImage: "basket")
                    }
                    .disabled(!model.basket.contains { $0 === node })
                } else if model.canRemove(node) {
                    Button {
                        model.addToBasket(node)
                    } label: {
                        Label("Add to Basket", systemImage: "basket.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button {
                    model.reveal(node)
                } label: {
                    Image(systemName: "folder")
                }
                .help("Show in Finder")
                if let parent = node.parent, node !== model.folder {
                    Button {
                        model.selection = parent === model.folder ? nil : parent
                    } label: {
                        Image(systemName: "arrow.up.left")
                    }
                    .help("Select Enclosing Folder")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FolderList: View {
    @Environment(AppModel.self) private var model
    let folder: FileNode

    private static let rowLimit = 400

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(folder.children.prefix(Self.rowLimit)) { child in
                    FolderRow(node: child, total: folder.size)
                }
                if folder.looseCount > 0 {
                    HStack {
                        Image(systemName: "square.grid.3x3")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text(verbatim: L("%@ small files", formatCount(folder.looseCount)))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(verbatim: formatBytes(folder.looseBytes))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                if folder.children.count > Self.rowLimit {
                    Text(verbatim: L("%@ smaller items not listed", formatCount(folder.children.count - Self.rowLimit)))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(8)
                }
            }
        }
    }
}

private struct FolderRow: View {
    @Environment(AppModel.self) private var model
    let node: FileNode
    let total: Int64

    var body: some View {
        let level = model.verdict(for: node).level
        let isSelected = model.selection === node
        let fraction = total > 0 ? CGFloat(node.size) / CGFloat(total) : 0
        HStack(spacing: 8) {
            Image(systemName: node.isDirectory && !node.isPackage ? "folder.fill" : "doc.fill")
                .foregroundStyle(level.color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(verbatim: node.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if model.isInBasket(node) {
                        Image(systemName: "basket.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer(minLength: 6)
                    Text(verbatim: formatBytes(node.size))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                GeometryReader { geometry in
                    Capsule()
                        .fill(level.color.opacity(0.75))
                        .frame(width: max(2, geometry.size.width * fraction))
                }
                .frame(height: 3)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear)
        .contentShape(Rectangle())
        .gesture(TapGesture(count: 2).onEnded { model.enter(node) })
        .simultaneousGesture(TapGesture().onEnded { model.selection = node })
        .contextMenu { NodeActions(node: node) }
    }
}

/// Explains the gap between what the files add up to and what the disk
/// reports as used.
private struct AccountingNote: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let volume = model.volume, let root = model.root, let stats = model.stats {
            let gap = max(0, volume.used - root.size)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: L("Files found: %@ of %@ in use", formatBytes(root.size), formatBytes(volume.used)))
                    .fontWeight(.medium)
                Text(verbatim: L("%@ not on the map: folders macOS keeps private (%@ unreadable), snapshots, swap and space the system frees by itself.", formatBytes(gap), formatCount(stats.inaccessible)))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.hasFullDiskAccess {
                    Button("Turn On Full Disk Access…") { model.openFullDiskAccessSettings() }
                        .buttonStyle(.link)
                }
            }
            .font(.caption)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
