import DiskCore
import QuickLookThumbnailing
import SwiftUI

/// Small preview of a file: its real thumbnail when macOS can make one,
/// otherwise its icon.
struct ThumbnailView: View {
    let path: String
    var side: CGFloat = 34
    /// Off for cloud-only files: making a thumbnail could download them.
    var loadsThumbnail = true
    @State private var image: NSImage?

    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .task(id: path) {
                guard loadsThumbnail else { return }
                if let cached = Self.cache.object(forKey: path as NSString) {
                    image = cached
                    return
                }
                image = nil
                let request = QLThumbnailGenerator.Request(
                    fileAt: URL(fileURLWithPath: path), size: CGSize(width: side, height: side),
                    scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
                if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    Self.cache.setObject(representation.nsImage, forKey: path as NSString)
                    image = representation.nsImage
                }
            }
    }
}

/// One file or folder in a list: basket checkbox, thumbnail, name, where it
/// is, when it was modified and its size.
struct FileRow: View {
    @Environment(AppModel.self) private var model
    let node: FileNode
    /// Folder the list is about; the row shows the path relative to it.
    var basePath: String?
    var isSelected = false

    var body: some View {
        let path = node.path
        HStack(spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { model.isInBasket(node) },
                    set: { $0 ? model.addToBasket(node) : model.removeFromBasket(node) })
            )
            .labelsHidden()
            .disabled(!model.canRemove(node))
            ThumbnailView(path: path, loadsThumbnail: !node.isCloudOnly)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(verbatim: node.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if node.isCloudOnly {
                        Image(systemName: "icloud")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Only in iCloud: it takes no space on this Mac.")
                    }
                }
                Text(verbatim: location(of: path))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 8)
            Text(verbatim: Date(timeIntervalSince1970: TimeInterval(node.modified)).formatted(date: .abbreviated, time: .omitted))
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .trailing)
            Text(verbatim: formatBytes(node.size))
                .monospacedDigit()
                .frame(width: 80, alignment: .trailing)
            Button {
                model.previewURL = URL(fileURLWithPath: path)
            } label: {
                Image(systemName: "eye")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Quick Look")
            .disabled(node.isCloudOnly)
            Button {
                model.reveal(path: path)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Show in Finder")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Quick Look") { model.previewURL = URL(fileURLWithPath: path) }
                .disabled(node.isCloudOnly)
            Button("Show in Finder") { model.reveal(path: path) }
            Button("Show on Map") { model.showOnMap(node) }
        }
    }

    private func location(of path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        guard let basePath else { return folder }
        if folder == basePath { return "" }
        return folder.hasPrefix(basePath + "/") ? String(folder.dropFirst(basePath.count + 1)) : folder
    }
}

/// Card background shared by the tool screens.
struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

extension View {
    func card() -> some View { modifier(Card()) }
}
