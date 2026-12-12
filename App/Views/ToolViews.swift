import DiskCore
import SwiftUI

// MARK: - Apps

/// Installed apps by size or by last use, with an uninstaller that also
/// finds what each app left in the Library.
struct AppsView: View {
    @Environment(AppModel.self) private var model

    enum Order: Hashable {
        case size
        case lastUsed
        case name
    }

    @State private var order: Order = .size

    var body: some View {
        let apps = sorted(model.apps)
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text(verbatim: L("%@ apps · %@", formatCount(apps.count), formatBytes(apps.reduce(0) { $0 + $1.size })))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Spacer()
                Picker("", selection: $order) {
                    Text("Largest first").tag(Order.size)
                    // macOS does not always record when an app was last used.
                    if apps.contains(where: { $0.lastUsed != nil }) {
                        Text("Least recently used first").tag(Order.lastUsed)
                    }
                    Text("By name").tag(Order.name)
                }
                .labelsHidden()
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(apps) { app in
                        AppRow(app: app)
                        Divider()
                    }
                }
                .card()
                .padding(16)
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func sorted(_ apps: [InstalledApp]) -> [InstalledApp] {
        switch order {
        case .size: return apps.sorted { $0.size > $1.size }
        case .lastUsed: return apps.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        case .name: return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

private struct AppRow: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                .resizable()
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: app.name)
                        .fontWeight(.medium)
                    if !app.version.isEmpty {
                        Text(verbatim: app.version)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if model.isRunning(app) {
                        Text("Open")
                            .font(.caption)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.green.opacity(0.2), in: Capsule())
                    }
                }
                Text(verbatim: detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(verbatim: app.size > 0 ? formatBytes(app.size) : "—")
                .monospacedDigit()
            Button("Uninstall…") { model.beginUninstall(app) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var detailText: String {
        guard let date = app.lastUsed else { return app.bundleID }
        return L("Last used %@", date.formatted(.relative(presentation: .named)))
    }
}

struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    let app: InstalledApp

    var body: some View {
        @Bindable var model = model
        let running = model.isRunning(app)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                    .resizable()
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: L("Uninstall %@", app.name))
                        .font(.title2.weight(.semibold))
                    Text(verbatim: app.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("The app and the items ticked below are moved to the Trash. Matching is by the app's exact identifier or name; untick anything you want to keep, such as documents or settings.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List {
                HStack {
                    Image(systemName: "app.fill")
                        .foregroundStyle(.secondary)
                    Text(verbatim: (app.path as NSString).lastPathComponent)
                    Spacer()
                    Text(verbatim: formatBytes(app.size))
                        .monospacedDigit()
                }
                ForEach(model.leftovers) { leftover in
                    HStack(spacing: 8) {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { model.leftoverSelection.contains(leftover.id) },
                                set: { isOn in
                                    if isOn {
                                        model.leftoverSelection.insert(leftover.id)
                                    } else {
                                        model.leftoverSelection.remove(leftover.id)
                                    }
                                })
                        )
                        .labelsHidden()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: leftover.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(verbatim: "Library › " + leftover.location)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(verbatim: formatBytes(leftover.size))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button {
                            model.reveal(path: leftover.path)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minHeight: 240)

            if running {
                Label("Quit the app before uninstalling it.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            HStack {
                if model.isTrashing {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel", role: .cancel) { model.uninstallTarget = nil }
                    .keyboardShortcut(.cancelAction)
                Button {
                    model.confirmUninstall(app)
                } label: {
                    Text(verbatim: L("Move %@ to the Trash", formatBytes(model.uninstallBytes(app))))
                }
                .buttonStyle(.borderedProminent)
                .disabled(running || model.isTrashing)
            }
        }
        .padding(20)
        .frame(width: 640, height: 540)
    }
}

// MARK: - Large files

struct LargeFilesView: View {
    @Environment(AppModel.self) private var model

    @State private var minimumMegabytes = 100
    @State private var minimumAgeDays = 0

    private static let rowLimit = 500

    var body: some View {
        let _ = model.revision
        let cutoff = Int64(Date().timeIntervalSince1970) - Int64(minimumAgeDays) * 86_400
        let files = model.largeFiles.filter {
            $0.size >= Int64(minimumMegabytes) << 20 && (minimumAgeDays == 0 || $0.modified < cutoff)
        }
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text(verbatim: L("%@ in %@ files", formatBytes(files.reduce(0) { $0 + $1.size }), formatCount(files.count)))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Spacer()
                Picker("", selection: $minimumMegabytes) {
                    Text("Over 50 MB").tag(50)
                    Text("Over 100 MB").tag(100)
                    Text("Over 500 MB").tag(500)
                    Text("Over 1 GB").tag(1024)
                }
                .labelsHidden()
                .fixedSize()
                Picker("", selection: $minimumAgeDays) {
                    Text("Any age").tag(0)
                    Text("Unchanged for 6 months").tag(182)
                    Text("Unchanged for 1 year").tag(365)
                    Text("Unchanged for 2 years").tag(730)
                }
                .labelsHidden()
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your own files and app data, largest first. Caches, system files and the contents of apps are left out.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    LazyVStack(spacing: 0) {
                        if files.isEmpty {
                            Text("No files match these filters.")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 24)
                                .frame(maxWidth: .infinity)
                        }
                        ForEach(files.prefix(Self.rowLimit)) { node in
                            FileRow(node: node, basePath: NSHomeDirectory())
                        }
                    }
                    .card()
                }
                .padding(16)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - Duplicates

struct DuplicatesView: View {
    @Environment(AppModel.self) private var model

    private static let groupLimit = 200

    var body: some View {
        @Bindable var model = model
        let _ = model.revision
        VStack(spacing: 0) {
            switch model.duplicateState {
            case .idle:
                VStack(spacing: 14) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Find identical files")
                        .font(.title2.weight(.semibold))
                    Text("DiskRescue compares the content of your files of 1 MB or more. Caches, system files and the contents of apps are left out. Reading large files can take a few minutes.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 480)
                    Button("Find Duplicates") { model.findDuplicates() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .searching:
                VStack(spacing: 14) {
                    ProgressView(value: model.duplicateProgress)
                        .frame(width: 320)
                    Text("Comparing files…")
                        .foregroundStyle(.secondary)
                    Button("Cancel") { model.cancelDuplicateSearch() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done:
                results
            }
        }
        .confirmationDialog(
            L("Merge all copies as clones?"), isPresented: $model.confirmCloneAll, titleVisibility: .visible
        ) {
            Button("Merge as Clones") { model.mergeAsClones(model.duplicateGroups) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("No file is removed or moved. The copies keep their names, dates and content, but share their storage, so the space of the extra copies is freed at once. This cannot be undone from DiskRescue, and it is not needed: each file still behaves as an independent copy.")
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: L("%@ taken by extra copies", formatBytes(model.duplicateWastedBytes)))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                    Text(verbatim: L("%@ groups of identical files", formatCount(model.duplicateGroups.count)))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isCloning {
                    ProgressView().controlSize(.small)
                }
                Button("Search Again") { model.findDuplicates() }
                Button("Merge All as Clones…") { model.confirmCloneAll = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.duplicateGroups.isEmpty || model.isCloning)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("Two ways to recover the space: merge the copies as clones, which keeps every file and frees the space at once, or tick the copies you do not want and move them to the Trash.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.duplicateGroups.isEmpty {
                        Text("No duplicates found.")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 24)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(model.duplicateGroups.prefix(Self.groupLimit)) { group in
                        DuplicateGroupCard(group: group)
                    }
                    if model.duplicateGroups.count > Self.groupLimit {
                        Text(verbatim: L("%@ smaller groups not listed. Merging all as clones includes them.", formatCount(model.duplicateGroups.count - Self.groupLimit)))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(16)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct DuplicateGroupCard: View {
    @Environment(AppModel.self) private var model
    let group: DuplicateGroup

    var body: some View {
        let inBasket = group.files.filter { model.isInBasket($0) }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: L("%@ copies of %@ each", formatCount(group.files.count), formatBytes(group.fileSize)))
                    .font(.headline)
                Spacer()
                Button {
                    model.mergeAsClones([group])
                } label: {
                    Text(verbatim: L("Merge as Clones · frees %@", formatBytes(group.wasted)))
                }
                .disabled(model.isCloning)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            ForEach(group.files) { node in
                FileRow(node: node, basePath: NSHomeDirectory())
                    // Always keep at least one copy out of the basket.
                    .disabled(!model.isInBasket(node) && inBasket >= group.files.count - 1)
            }
        }
        .card()
    }
}
