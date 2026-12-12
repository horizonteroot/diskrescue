import DiskCore
import QuickLook
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.phase {
            case .welcome:
                WelcomeView()
            case .scanning:
                ScanningView()
            case .ready:
                ExplorerView()
            }
        }
        .sheet(isPresented: $model.showReview) {
            ReviewSheet()
                .environment(model)
        }
        .sheet(item: $model.uninstallTarget) { app in
            UninstallSheet(app: app)
                .environment(model)
        }
        .quickLookPreview($model.previewURL)
        .sheet(isPresented: $model.showOutcomes) {
            OutcomeSheet()
                .environment(model)
        }
        .confirmationDialog(
            L("Empty the Trash?"), isPresented: $model.confirmEmptyTrash, titleVisibility: .visible
        ) {
            Button("Empty Trash", role: .destructive) { model.emptyTrash() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything in the Trash is deleted permanently. This cannot be undone.")
        }
        .alert(
            model.errorMessage ?? "",
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        }
    }
}

// MARK: - Explorer

struct ExplorerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar()
            Divider()
            switch model.mode {
            case .overview:
                OverviewView()
            case .map:
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        TreemapView()
                        Divider()
                        LegendBar()
                    }
                    Divider()
                    SidebarView()
                        .frame(width: 340)
                }
            case .cleanup:
                CleanupView()
            case .folders:
                FoldersView()
            case .apps:
                AppsView()
            case .largeFiles:
                LargeFilesView()
            case .duplicates:
                DuplicatesView()
            }
            if !model.basket.isEmpty {
                Divider()
                BasketBar()
            }
        }
        .background(.background)
    }
}

struct HeaderBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 10) {
            Picker("", selection: $model.mode) {
                Text("Summary").tag(AppModel.Mode.overview)
                Text("Map").tag(AppModel.Mode.map)
                Text("Cleanup").tag(AppModel.Mode.cleanup)
                Text("Folders").tag(AppModel.Mode.folders)
                Text("Apps").tag(AppModel.Mode.apps)
                Text("Large Files").tag(AppModel.Mode.largeFiles)
                Text("Duplicates").tag(AppModel.Mode.duplicates)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            if model.mode == .map {
                Button {
                    model.goUp()
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(model.folder?.parent == nil)
                .help("Enclosing Folder")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    if model.mode == .map, let folder = model.folder {
                        ForEach(folder.ancestors) { ancestor in
                            Button(displayName(ancestor)) { model.enter(ancestor) }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Text(verbatim: displayName(folder))
                            .fontWeight(.semibold)
                        Text(verbatim: formatBytes(folder.size))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 6)
                    }
                }
            }
            .defaultScrollAnchor(.trailing)

            Spacer(minLength: 12)

            if let volume = model.volume {
                Text(verbatim: L("%@ free", formatBytes(volume.available)))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            Menu {
                Button("Scan Whole Disk") { model.scan("/") }
                Button("Scan Home Folder") { model.scan(NSHomeDirectory()) }
                Button("Choose Folder…") { model.chooseFolderAndScan() }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            } primaryAction: {
                model.rescan()
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func displayName(_ node: FileNode) -> String {
        if node.parent != nil { return node.name }
        return node.name == "/" ? L("Whole disk") : (node.name as NSString).lastPathComponent
    }
}

struct LegendBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            ForEach(MapCategory.allCases, id: \.self) { category in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(category.color)
                        .frame(width: 12, height: 12)
                    Text(verbatim: category.title)
                }
            }
            Spacer()
            Text("Click to select · Double-click to open · Right-click for actions")
                .foregroundStyle(.tertiary)
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

// MARK: - Basket

struct BasketBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "basket.fill")
                .foregroundStyle(Color.accentColor)
            Text(verbatim: L("%@ items in the basket · %@", formatCount(model.basket.count), formatBytes(model.basketBytes)))
                .fontWeight(.medium)
                .monospacedDigit()
            Spacer()
            Button("Empty Basket") { model.clearBasket() }
            Button("Review and Move to Trash…") { model.showReview = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

struct ReviewSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review before moving to the Trash")
                .font(.title2.weight(.semibold))
            Text(verbatim: L("%@ selected. Nothing is deleted permanently: items go to the Trash and the space is freed when you empty it.", formatBytes(model.basketBytes)))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List {
                ForEach(model.basket) { node in
                    let verdict = model.verdict(for: node)
                    HStack(spacing: 10) {
                        Image(systemName: verdict.level.symbol)
                            .foregroundStyle(verdict.level.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: node.name)
                                .lineLimit(1)
                            Text(verbatim: node.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Text(verbatim: formatBytes(node.size))
                            .monospacedDigit()
                        Button {
                            model.removeFromBasket(node)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Remove from Basket")
                    }
                }
            }
            .frame(minHeight: 220)

            HStack {
                if model.isTrashing {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel", role: .cancel) { model.showReview = false }
                    .keyboardShortcut(.cancelAction)
                Button("Move to Trash") { model.trashBasket() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.basket.isEmpty || model.isTrashing)
            }
        }
        .padding(20)
        .frame(width: 640, height: 480)
    }
}

struct OutcomeSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let moved = model.outcomes.filter(\.succeeded)
        let failed = model.outcomes.filter { !$0.succeeded }
        VStack(alignment: .leading, spacing: 14) {
            Label {
                Text(verbatim: L("%@ items moved to the Trash", formatCount(moved.count)))
                    .font(.title2.weight(.semibold))
            } icon: {
                Image(systemName: "trash.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title)
            }
            Text("The space is freed when you empty the Trash. Until then every item can be put back from the Cleanup tab.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !failed.isEmpty {
                Text(verbatim: L("%@ could not be moved:", formatCount(failed.count)))
                    .font(.headline)
                List(failed, id: \.path) { outcome in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: outcome.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: message(for: outcome))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 120)
            }

            HStack {
                Spacer()
                Button("Open Trash") { model.openTrash() }
                Button("Done") { model.showOutcomes = false }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func message(for outcome: TrashOutcome) -> String {
        switch outcome.result {
        case .trashed: return ""
        case .refused(let reason): return reason.explanation
        case .failed(let description): return description
        }
    }
}
