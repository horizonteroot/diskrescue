import DiskCore
import SwiftUI

/// Everything that is regenerated automatically, grouped and preselected,
/// plus the Trash and what was moved there in this session.
struct CleanupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let _ = model.revision
        VStack(spacing: 0) {
            CleanupSummary()
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.cleanupGroups.isEmpty {
                        Text("Nothing to clean up was found in the scanned folder.")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 30)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(model.cleanupGroups) { group in
                        CleanupGroupCard(group: group)
                    }
                    TrashCard()
                    if !model.history.isEmpty {
                        HistoryCard()
                    }
                }
                .padding(16)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
        }
        .confirmationDialog(
            L("Move %@ to the Trash?", formatBytes(model.cleanupSelectedBytes)),
            isPresented: $model.confirmCleanup, titleVisibility: .visible
        ) {
            Button("Move to Trash") { model.trashCleanupSelection() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: L("%@ items. Nothing is deleted permanently until you empty the Trash.", formatCount(model.selectedCleanupItems.count)))
        }
    }
}

private struct CleanupSummary: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: formatBytes(model.cleanupRegenerableBytes))
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("can be removed without losing anything: apps rebuild it when they need it")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.isTrashing {
                ProgressView().controlSize(.small)
            }
            Button {
                model.confirmCleanup = true
            } label: {
                Text(verbatim: L("Move %@ to the Trash…", formatBytes(model.cleanupSelectedBytes)))
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.cleanupSelection.isEmpty || model.isTrashing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }
}

private struct CleanupGroupCard: View {
    @Environment(AppModel.self) private var model
    let group: CleanupGroup
    @State private var expanded = false

    private static let collapsedLimit = 4

    var body: some View {
        let selected = group.items.filter { model.cleanupSelection.contains($0.id) }
        let visible = expanded ? group.items : Array(group.items.prefix(Self.collapsedLimit))
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { !selected.isEmpty },
                        set: { model.setCleanup(group.items, selected: $0) })
                )
                .labelsHidden()
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: group.kind.title)
                        .font(.headline)
                    Text(verbatim: group.kind.explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(verbatim: formatBytes(group.size))
                        .font(.headline)
                        .monospacedDigit()
                    Text(verbatim: L("%@ of %@ selected", formatCount(selected.count), formatCount(group.items.count)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)

            Divider()
            ForEach(visible) { item in
                CleanupRow(item: item)
            }
            if group.items.count > Self.collapsedLimit {
                Button {
                    expanded.toggle()
                } label: {
                    Text(verbatim: expanded ? L("Show fewer") : L("Show all %@", formatCount(group.items.count)))
                        .font(.callout)
                }
                .buttonStyle(.link)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

private struct CleanupRow: View {
    @Environment(AppModel.self) private var model
    let item: CleanupItem

    var body: some View {
        HStack(spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { model.cleanupSelection.contains(item.id) },
                    set: { model.setCleanup([item], selected: $0) })
            )
            .labelsHidden()
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: item.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.inUse {
                        Text("App is open")
                            .font(.caption)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.orange.opacity(0.2), in: Capsule())
                            .help("Quit the app before cleaning its cache.")
                    }
                }
                Text(verbatim: item.path)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer()
            Text(verbatim: formatBytes(item.size))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button {
                model.reveal(item.node)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Show in Finder")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

private struct TrashCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash")
                .font(.title2)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Trash")
                    .font(.headline)
                if let status = model.trashStatus {
                    Text(verbatim: L("%@ in %@ items. This space is only freed when the Trash is emptied.", formatBytes(status.bytes), formatCount(status.items)))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("DiskRescue cannot read the Trash without Full Disk Access. Empty it from the Finder.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button("Open Trash") { model.openTrash() }
            Button("Empty Trash…") { model.confirmEmptyTrash = true }
                .disabled((model.trashStatus?.items ?? 0) == 0 || model.isTrashing)
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

private struct HistoryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Moved to the Trash in this session")
                .font(.headline)
                .padding(12)
            Divider()
            ForEach(model.history) { record in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: record.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: record.originalPath)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Spacer()
                    Text(verbatim: formatBytes(record.size))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Put Back") { model.putBack(record) }
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

extension CleanupGroup.Kind {
    var title: String {
        switch self {
        case .userCaches: return L("App caches")
        case .appCaches: return L("Caches inside app data")
        case .developerCaches: return L("Developer tool caches")
        case .xcode: return L("Xcode build data")
        case .logs: return L("Logs")
        case .installers: return L("Installers in Downloads")
        case .orphans: return L("Data from apps that are no longer installed")
        }
    }

    var explanation: String {
        switch self {
        case .userCaches:
            return L("Temporary data apps keep to start faster. They recreate it as needed.")
        case .appCaches:
            return L("Browser-style caches that apps such as editors and chat clients keep next to their settings. Settings are not touched.")
        case .developerCaches:
            return L("Downloaded packages kept by tools like Homebrew, uv, npm or PlatformIO. They are downloaded again on the next install or build.")
        case .xcode:
            return L("Build products and device support files. Xcode recreates them on the next build.")
        case .logs:
            return L("Old log files written by apps.")
        case .installers:
            return L("Disk images and installers. Not selected by default: tick the ones whose app is already installed.")
        case .orphans:
            return L("Folders named after an app that is not on this Mac any more. Not selected by default: some belong to command-line tools or plug-ins, so check each one.")
        }
    }
}
