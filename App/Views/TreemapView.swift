import DiskCore
import SwiftUI

/// The map of the current folder: every block's area is its size on disk and
/// its colour is how safe it is to remove.
struct TreemapView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                TreemapCanvas(size: geometry.size)
                TreemapHighlight()
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let cell = model.cell(at: point)
                    model.setHover(cell?.cell.node, rect: cell?.cell.rect)
                case .ended:
                    model.clearHover()
                }
            }
            .gesture(
                SpatialTapGesture(count: 2).onEnded { tap in
                    if let cell = model.topLevelCell(at: tap.location) {
                        model.enter(cell.cell.node)
                    }
                }
            )
            .simultaneousGesture(
                SpatialTapGesture().onEnded { tap in
                    model.selection = model.cell(at: tap.location)?.cell.node
                }
            )
            .contextMenu {
                if let node = model.hovered ?? model.selection {
                    NodeActions(node: node)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

/// Menu items shared by the map and the list.
struct NodeActions: View {
    @Environment(AppModel.self) private var model
    let node: FileNode

    var body: some View {
        Text(verbatim: "\(node.name) · \(formatBytes(node.size))")
        Divider()
        if model.isInBasket(node) {
            Button("Remove from Basket") { model.removeFromBasket(node) }
        } else {
            Button("Add to Basket") { model.addToBasket(node) }
                .disabled(!model.canRemove(node))
        }
        if node.isDirectory {
            Button("Open in Map") { model.enter(node) }
        }
        Button("Show in Finder") { model.reveal(node) }
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(node.path, forType: .string)
        }
    }
}

private struct TreemapCanvas: View {
    @Environment(AppModel.self) private var model
    let size: CGSize

    var body: some View {
        let cells = model.cells(for: size)
        let selection = model.selection
        Canvas(rendersAsynchronously: false) { context, _ in
            for item in cells {
                draw(item, in: &context)
            }
            if let selection {
                for item in cells where item.cell.node === selection && item.cell.kind != .looseFiles {
                    context.stroke(
                        Path(roundedRect: item.cell.rect.insetBy(dx: 1, dy: 1), cornerRadius: 2),
                        with: .color(.primary), lineWidth: 2.5)
                }
            }
        }
    }

    private func draw(_ item: DisplayCell, in context: inout GraphicsContext) {
        let cell = item.cell
        let rect = cell.rect
        let color = item.verdict.mapCategory.color
        let inBasket = model.isInBasket(cell.node) && (cell.kind != .looseFiles || basketCoversLoose(cell.node))

        switch cell.kind {
        case .container:
            context.fill(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(color.opacity(0.16)))
            context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(color.opacity(0.55)), lineWidth: 1)
            if cell.headerHeight > 0 {
                let header = CGRect(x: rect.minX + 4, y: rect.minY + 1, width: rect.width - 8, height: cell.headerHeight)
                drawLabel("\(cell.node.name)  \(formatBytes(cell.node.size))", in: header, weight: .semibold, context: &context)
            }
        case .leaf, .looseFiles:
            let isLoose = cell.kind == .looseFiles
            let opacity = isLoose ? 0.40 : 0.72 + 0.28 * item.shade
            let block = rect.insetBy(dx: 0.75, dy: 0.75)
            context.fill(Path(roundedRect: block, cornerRadius: 1.5), with: .color(color.opacity(opacity)))
            if rect.width >= 54 && rect.height >= 18 {
                let name = isLoose ? L("%@ small files", formatCount(cell.node.looseCount)) : cell.node.name
                let size = isLoose ? cell.node.looseBytes : cell.node.size
                let label = rect.insetBy(dx: 4, dy: 3)
                drawLabel(name, in: label, weight: .medium, context: &context)
                if rect.height >= 34 {
                    let second = CGRect(x: label.minX, y: label.minY + 13, width: label.width, height: 13)
                    drawLabel(formatBytes(size), in: second, weight: .regular, context: &context)
                }
            }
        }

        if inBasket && cell.kind != .container {
            context.fill(Path(rect), with: .color(.black.opacity(0.5)))
            if rect.width >= 22 && rect.height >= 22 {
                context.draw(
                    Text(Image(systemName: "basket.fill")).font(.system(size: 12)).foregroundStyle(.white),
                    at: CGPoint(x: rect.maxX - 11, y: rect.maxY - 11))
            }
        }
    }

    /// The small-files block belongs to its folder: it is only marked when
    /// the folder itself, or one above it, is in the basket.
    private func basketCoversLoose(_ node: FileNode) -> Bool {
        model.isInBasket(node)
    }

    private func drawLabel(_ text: String, in rect: CGRect, weight: Font.Weight, context: inout GraphicsContext) {
        guard rect.width > 8, rect.height > 8 else { return }
        var clipped = context
        clipped.clip(to: Path(rect))
        clipped.draw(
            Text(verbatim: text).font(.system(size: 10.5, weight: weight)).foregroundStyle(.primary),
            at: CGPoint(x: rect.minX, y: rect.minY), anchor: .topLeading)
    }
}

/// Outline and tooltip for the block under the pointer. Kept apart from the
/// canvas so moving the mouse does not redraw the whole map.
private struct TreemapHighlight: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            if let node = model.hovered, let rect = model.hoveredRect {
                Rectangle()
                    .strokeBorder(Color.primary.opacity(0.9), lineWidth: 1.5)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)

                let tipWidth: CGFloat = 300
                let x = min(max(rect.midX, tipWidth / 2 + 6), geometry.size.width - tipWidth / 2 - 6)
                let below = rect.maxY + 34 < geometry.size.height
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(node.name) · \(formatBytes(node.size))")
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: node.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(width: tipWidth, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                .position(x: x, y: below ? rect.maxY + 22 : max(22, rect.minY - 22))
            }
        }
        .allowsHitTesting(false)
    }
}
