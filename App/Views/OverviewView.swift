import DiskCore
import SwiftUI

/// First screen after a scan: what to clean and how much each step gives
/// back, then where the space goes and why.
struct OverviewView: View {
    @Environment(AppModel.self) private var model

    private struct Recommendation: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
        /// Space the step can give back; nil when it is not known yet.
        let bytes: Int64?
        /// Nothing is lost by doing it.
        let isSafe: Bool
        let actionTitle: String
        let action: () -> Void
    }

    var body: some View {
        let _ = model.revision
        let recommendations = makeRecommendations()
        let safeTotal = recommendations.filter(\.isSafe).reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headline(safeTotal: safeTotal)

                Text("What to clean")
                    .font(.title2.weight(.bold))
                if recommendations.isEmpty {
                    Text("Nothing stands out. Use the map to look for folders you no longer need.")
                        .foregroundStyle(.secondary)
                }
                VStack(spacing: 0) {
                    ForEach(Array(recommendations.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider() }
                        row(item)
                    }
                }
                .card()

                ChangesSection()

                Text("Where the space goes, and why")
                    .font(.title2.weight(.bold))
                    .padding(.top, 6)
                VStack(spacing: 0) {
                    let largest = model.spaceHogs.first?.size ?? 1
                    ForEach(Array(model.spaceHogs.enumerated()), id: \.element.id) { index, hog in
                        if index > 0 { Divider() }
                        HogRow(rank: index + 1, hog: hog, largest: largest, total: model.root?.size ?? 1)
                    }
                }
                .card()
            }
            .padding(20)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
    }

    private func headline(safeTotal: Int64) -> some View {
        HStack(spacing: 22) {
            if let volume = model.volume {
                let fraction = volume.total > 0 ? Double(volume.used) / Double(volume.total) : 0
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.08), lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(
                            fraction > 0.9 ? Color(red: 0.88, green: 0.32, blue: 0.24) : MapCategory.userFiles.color,
                            style: StrokeStyle(lineWidth: 12, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(verbatim: fraction.formatted(.percent.precision(.fractionLength(0))))
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                        Text("full")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 104, height: 104)
                .padding(6)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: L("You can free %@ without losing anything", formatBytes(safeTotal)))
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                if let volume = model.volume {
                    Text(verbatim: L("%@ free now of %@. The steps marked \"No risk\" below only remove what apps rebuild or what is duplicated; the rest need your review.", formatBytes(volume.available), formatBytes(volume.total)))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button {
                model.mode = .map
            } label: {
                Label("Open the Map", systemImage: "square.grid.3x3.square")
            }
            .controlSize(.large)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MapCategory.safe.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private func row(_ item: Recommendation) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: item.symbol)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(
                    (item.isSafe ? MapCategory.safe.color : MapCategory.appData.color).gradient,
                    in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(verbatim: item.title)
                        .font(.headline)
                    Text(verbatim: item.isSafe ? L("No risk") : L("Review"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            (item.isSafe ? MapCategory.safe.color : MapCategory.appData.color).opacity(0.22),
                            in: Capsule())
                }
                Text(verbatim: item.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if let bytes = item.bytes {
                Text(verbatim: formatBytes(bytes))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }
            Button(item.actionTitle, action: item.action)
                .frame(minWidth: 150, alignment: .trailing)
        }
        .padding(12)
    }

    private func makeRecommendations() -> [Recommendation] {
        var list: [Recommendation] = []
        let home = NSHomeDirectory()

        let regenerable = model.cleanupRegenerableBytes
        if regenerable > 0 {
            list.append(
                Recommendation(
                    id: "cleanup", symbol: "sparkles", title: L("Clear caches and logs"),
                    detail: L("Temporary data from apps and developer tools. They rebuild or download it again when they need it."),
                    bytes: regenerable, isSafe: true, actionTitle: L("Go to Cleanup")
                ) { model.mode = .cleanup })
        }
        if let trash = model.trashStatus, trash.bytes > 0 {
            list.append(
                Recommendation(
                    id: "trash", symbol: "trash", title: L("Empty the Trash"),
                    detail: L("What you already threw away still takes space until the Trash is emptied."),
                    bytes: trash.bytes, isSafe: true, actionTitle: L("Empty Trash…")
                ) { model.confirmEmptyTrash = true })
        }
        switch model.duplicateState {
        case .done where model.duplicateWastedBytes > 0:
            list.append(
                Recommendation(
                    id: "duplicates", symbol: "doc.on.doc", title: L("Merge duplicate files"),
                    detail: L("Identical files stored more than once. Merging them as clones keeps every file in its place and frees the extra copies at once."),
                    bytes: model.duplicateWastedBytes, isSafe: true, actionTitle: L("Go to Duplicates")
                ) { model.mode = .duplicates })
        case .idle:
            list.append(
                Recommendation(
                    id: "duplicates", symbol: "doc.on.doc", title: L("Look for duplicate files"),
                    detail: L("Not searched yet. It compares the content of your larger files and usually takes under a minute."),
                    bytes: nil, isSafe: true, actionTitle: L("Find Duplicates")
                ) {
                    model.mode = .duplicates
                    model.findDuplicates()
                })
        default:
            break
        }

        let yearAgo = Int64(Date().timeIntervalSince1970) - 365 * 86_400
        let stale = model.largeFiles.filter { $0.size >= 100 << 20 && $0.modified < yearAgo }
        if !stale.isEmpty {
            list.append(
                Recommendation(
                    id: "large", symbol: "scalemass", title: L("Review large files you have not touched in a year"),
                    detail: L("%@ files over 100 MB unchanged for more than a year. Good candidates to move to an external disk or remove.", formatCount(stale.count)),
                    bytes: stale.reduce(0) { $0 + $1.size }, isSafe: false, actionTitle: L("Go to Large Files")
                ) { model.mode = .largeFiles })
        }
        for group in model.cleanupGroups where !group.isRegenerable {
            let isInstallers = group.kind == .installers
            list.append(
                Recommendation(
                    id: group.kind.rawValue, symbol: isInstallers ? "shippingbox" : "questionmark.folder",
                    title: isInstallers ? L("Remove installers you no longer need") : L("Remove data from apps you uninstalled"),
                    detail: isInstallers
                        ? L("%@ disk images and installers in Downloads. Once the app is installed they are no longer needed.", formatCount(group.items.count))
                        : L("%@ folders named after apps that are not on this Mac any more. Check each one before removing it.", formatCount(group.items.count)),
                    bytes: group.size, isSafe: false, actionTitle: L("Go to Cleanup")
                ) { model.mode = .cleanup })
        }
        for (folder, title) in [
            (UserFolder.downloads, L("Tidy up Downloads")), (.desktop, L("Tidy up the Desktop")),
            (.documents, L("Tidy up Documents")),
        ] {
            guard let size = model.root?.descendant(atPath: folder.path)?.size, size >= 1 << 30 else { continue }
            list.append(
                Recommendation(
                    id: folder.rawValue, symbol: "folder", title: title,
                    detail: L("See it by type and by age, with screenshots, installers, extracted archives and old files already picked out."),
                    bytes: size, isSafe: false, actionTitle: L("Go to Folders")
                ) {
                    model.userFolder = folder
                    model.mode = .folders
                })
        }
        if model.scanPath == "/", let volume = model.volume, let root = model.root {
            let hidden = volume.used - root.size
            if hidden >= 10 << 30, !model.hasFullDiskAccess {
                list.append(
                    Recommendation(
                        id: "hidden", symbol: "eye.slash", title: L("Let DiskRescue see the rest of the disk"),
                        detail: L("The disk reports this much more in use than the files DiskRescue could read. Part of it is in folders macOS hides (Mail, Photos, other apps' data); with Full Disk Access they appear on the map."),
                        bytes: hidden, isSafe: false, actionTitle: L("Open System Settings")
                    ) { model.openFullDiskAccessSettings() })
            }
        }
        _ = home
        return list.sorted { lhs, rhs in
            if lhs.isSafe != rhs.isSafe { return lhs.isSafe }
            return (lhs.bytes ?? 0) > (rhs.bytes ?? 0)
        }
    }
}

private struct HogRow: View {
    @Environment(AppModel.self) private var model
    let rank: Int
    let hog: SpaceHog
    let largest: Int64
    let total: Int64

    var body: some View {
        let color = hog.verdict.mapCategory.color
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(rank)")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: hog.node.name)
                        .font(.headline)
                    Text(verbatim: displayPath)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer(minLength: 8)
                    Text(verbatim: (Double(hog.size) / Double(max(1, total))).formatted(.percent.precision(.fractionLength(0))))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text(verbatim: formatBytes(hog.size))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .frame(width: 96, alignment: .trailing)
                }
                GeometryReader { geometry in
                    Capsule()
                        .fill(color.gradient)
                        .frame(width: max(4, geometry.size.width * CGFloat(hog.size) / CGFloat(max(1, largest))))
                }
                .frame(height: 8)
                Text(verbatim: hog.known?.explanation ?? hog.verdict.reason.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Show on Map") { model.showOnMap(hog.node) }
                    switch hog.known {
                    case .caches:
                        Button("Go to Cleanup") { model.mode = .cleanup }
                    case .applications:
                        Button("Go to Apps") { model.mode = .apps }
                    case .downloads, .desktop, .documents:
                        Button("Go to Folders") {
                            model.userFolder = hog.known == .desktop ? .desktop : hog.known == .documents ? .documents : .downloads
                            model.mode = .folders
                        }
                    case .trash:
                        Button("Empty Trash…") { model.confirmEmptyTrash = true }
                    default:
                        EmptyView()
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(12)
    }

    private var displayPath: String {
        let folder = (hog.path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        return folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder
    }
}

/// What grew and what shrank since an earlier scan of the same folder.
private struct ChangesSection: View {
    @Environment(AppModel.self) private var model

    private static let growth = Color(red: 0.88, green: 0.32, blue: 0.24)

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("What changed since the last scan")
                .font(.title2.weight(.bold))
            Spacer()
            if model.earlierScans.count > 1, let base = model.comparisonBase {
                Menu {
                    ForEach(model.earlierScans) { entry in
                        Button(Self.dateText(entry.date)) { model.compare(with: entry) }
                    }
                } label: {
                    Text(verbatim: L("Compared with %@", Self.dateText(base.date)))
                }
                .fixedSize()
            }
        }
        .padding(.top, 6)

        if let comparison = model.comparison {
            VStack(spacing: 0) {
                summary(comparison)
                ForEach(comparison.changes) { change in
                    Divider()
                    row(change)
                }
            }
            .card()
        } else {
            Text("This is the first scan of this folder. From the next one on, this section shows what grew and what shrank.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func summary(_ comparison: ScanComparison) -> some View {
        let delta = comparison.totalDelta
        let title = delta == 0
            ? L("Same size as before")
            : delta > 0 ? L("%@ more in use", formatBytes(delta)) : L("%@ less in use", formatBytes(-delta))
        var detail = L("Compared with the scan of %@ (%@).", Self.dateText(comparison.previousDate), MenuBarPanel.relative(comparison.previousDate))
        if let freeDelta = comparison.freeDelta, let free = model.volume?.available {
            detail += " " + L("Free space went from %@ to %@.", formatBytes(free - freeDelta), formatBytes(free))
        }
        if comparison.changes.isEmpty {
            detail += " " + L("Nothing changed by more than 100 MB.")
        }
        return HStack(spacing: 12) {
            Image(systemName: delta > 0 ? "arrow.up.right" : delta < 0 ? "arrow.down.right" : "equal")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(
                    (delta > 0 ? Self.growth : delta < 0 ? MapCategory.safe.color : MapCategory.protected.color).gradient,
                    in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.headline)
                    .monospacedDigit()
                Text(verbatim: detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if comparison.accessChanged {
                    Text("Full Disk Access was not the same in that scan, so folders that macOS protects show up as new or removed.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func row(_ change: ScanChange) -> some View {
        let grew = change.delta > 0
        let color = grew ? Self.growth : MapCategory.safe.color
        return HStack(spacing: 12) {
            Image(systemName: grew ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill")
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: change.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(verbatim: displayFolder(change.path))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Text(verbatim: history(change))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 10)
            Text(verbatim: (grew ? "+" : "\u{2212}") + formatBytes(abs(change.delta)))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
            Button("Show on Map") { model.showOnMap(path: change.path) }
                .controlSize(.small)
                .disabled(change.after == nil)
        }
        .padding(12)
    }

    private func history(_ change: ScanChange) -> String {
        switch (change.before, change.after) {
        case (let before?, let after?):
            return L("%@ before, %@ now", formatBytes(before), formatBytes(after))
        case (nil, let after?):
            return L("New, or was under 50 MB before. %@ now", formatBytes(after))
        case (let before?, nil):
            return L("Removed, or now under 50 MB. %@ before", formatBytes(before))
        case (nil, nil):
            return ""
        }
    }

    private func displayFolder(_ path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        return folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder
    }

    static func dateText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}

extension KnownLocation {
    /// What the place holds and how to make it smaller.
    var explanation: String {
        switch self {
        case .garmin:
            return L("Maps that Garmin Express downloaded to install on your devices. It keeps each version it has downloaded; older versions can usually be removed, and Garmin Express downloads a map again if a device needs it. Check the Duplicates tab too: the same map is often stored twice.")
        case .deviceBackups:
            return L("Backups of iPhones and iPads made on this Mac. Delete the ones you no longer need from the Finder (select the device, then Manage Backups) rather than by hand.")
        case .simulators:
            return L("Simulated devices for Xcode, each with its own copy of the system. Delete the ones you do not use from Xcode.")
        case .xcode:
            return L("Xcode's build data, archives and device support files. Build data is recreated on the next build; archives are your past builds, so keep the ones you still need.")
        case .docker:
            return L("Docker's disk with its images, containers and volumes. Free space from Docker itself by pruning unused images; do not delete the file by hand.")
        case .virtualMachines:
            return L("Disks of virtual machines. They are as large as the system inside them; remove machines you no longer use from the app that created them.")
        case .aiModels:
            return L("Language models downloaded to run on this Mac. Each takes several gigabytes; remove the ones you do not use from the app that downloaded them.")
        case .messages:
            return L("Photos, videos and files received in Messages. Review the largest attachments in System Settings, under General, Storage.")
        case .mail:
            return L("Mail and attachments downloaded by Mail. Removing old messages with large attachments in Mail shrinks it.")
        case .photoLibrary:
            return L("Your Photos library. With iCloud Photos, the option to optimise Mac storage keeps small versions here and the originals in iCloud.")
        case .autodesk:
            return L("Autodesk software such as Fusion installs itself here instead of in Applications. If you no longer use it, remove it with Autodesk's own uninstaller.")
        case .embeddedToolchains:
            return L("Compilers and frameworks for microcontroller boards (PlatformIO, Arduino, ESP-IDF). Each board family adds its own; the ones you do not use can be removed and are downloaded again when a project needs them.")
        case .nodeModules:
            return L("Packages installed for a JavaScript project. They come back with the project's install command.")
        case .videoCache:
            return L("Render and media caches from video editing. They speed up playback of current projects and can be cleared from the editor when a project is finished.")
        case .games:
            return L("Installed games. Remove the ones you no longer play from the launcher.")
        case .editorData:
            return L("Extensions, per-project history and caches of your code editor. Workspace storage builds up with every project you open.")
        case .caches:
            return L("Caches. Safe to clear from the Cleanup tab; apps rebuild them.")
        case .trash:
            return L("Items already in the Trash. Empty it to get the space back.")
        case .downloads:
            return L("Everything you have downloaded. Installers, archives and files used once pile up here; the Folders tab sorts them out.")
        case .movies:
            return L("Your videos. Video is the heaviest kind of file; finished projects and raw footage are good candidates for an external disk.")
        case .music:
            return L("Your music and audio projects.")
        case .pictures:
            return L("Your pictures outside the Photos library.")
        case .desktop:
            return L("Files on your Desktop. The Folders tab shows them by type and age.")
        case .documents:
            return L("Your documents. The Folders tab shows them by type and age.")
        case .applications:
            return L("Your installed apps. The Apps tab lists them by size and uninstalls them together with their leftovers.")
        case .system:
            return L("macOS itself. This is normal and cannot be reduced.")
        }
    }
}
