import CoreGraphics
import Foundation

/// One rectangle of a treemap.
public struct TreemapCell: Sendable {
    public enum Kind: Sendable {
        /// A directory drawn as a frame; its children follow in the list.
        case container
        /// A file, a package, or a directory too small or deep to open up.
        case leaf
        /// The small files directly inside `node`, shown as one block.
        case looseFiles
    }

    public let node: FileNode
    public let rect: CGRect
    public let depth: Int
    public let kind: Kind
    /// Height reserved at the top of a container for its title; 0 if none.
    public let headerHeight: CGFloat
}

public struct TreemapOptions: Sendable {
    public var maxDepth = 7
    /// Rectangles with a side shorter than this are not emitted.
    public var minSide: CGFloat = 2
    public var padding: CGFloat = 2
    public var headerHeight: CGFloat = 15
    public var showPackageContents = false
    public init() {}
}

/// Squarified treemap layout (Bruls, Huizing and van Wijk): every item gets
/// an area proportional to its size, with rectangles kept close to squares.
public enum Treemap {
    /// Lays out the contents of `root` inside `rect`. Cells are returned
    /// parents first, so the last cell containing a point is the deepest.
    public static func layout(root: FileNode, in rect: CGRect, options: TreemapOptions = TreemapOptions()) -> [TreemapCell] {
        var cells: [TreemapCell] = []
        layoutChildren(of: root, in: rect, depth: 1, options: options, into: &cells)
        return cells
    }

    private static func layoutChildren(
        of node: FileNode, in rect: CGRect, depth: Int, options: TreemapOptions, into cells: inout [TreemapCell]
    ) {
        guard rect.width >= options.minSide, rect.height >= options.minSide, node.size > 0 else { return }

        // Children are already sorted by size; slot the loose-files block in.
        var items: [(size: Int64, child: FileNode?)] = []
        items.reserveCapacity(node.children.count + 1)
        var loosePlaced = node.looseBytes <= 0
        for child in node.children where child.size > 0 {
            if !loosePlaced && node.looseBytes >= child.size {
                items.append((node.looseBytes, nil))
                loosePlaced = true
            }
            items.append((child.size, child))
        }
        if !loosePlaced { items.append((node.looseBytes, nil)) }

        let total = items.reduce(Int64(0)) { $0 + $1.size }
        guard total > 0 else { return }

        // Drop the tail of items that would cover less than a pixel.
        let scale = Double(rect.width * rect.height) / Double(total)
        if let cut = items.firstIndex(where: { Double($0.size) * scale < 1 }) {
            items.removeSubrange(cut...)
        }
        let rects = squarify(items.map { Double($0.size) * scale }, in: rect)

        for (item, itemRect) in zip(items, rects) {
            guard itemRect.width >= options.minSide, itemRect.height >= options.minSide else { continue }
            if let child = item.child {
                place(child, in: itemRect, depth: depth, options: options, into: &cells)
            } else {
                cells.append(TreemapCell(node: node, rect: itemRect, depth: depth, kind: .looseFiles, headerHeight: 0))
            }
        }
    }

    private static func place(
        _ node: FileNode, in rect: CGRect, depth: Int, options: TreemapOptions, into cells: inout [TreemapCell]
    ) {
        let canOpen = node.isDirectory
            && (!node.isPackage || options.showPackageContents)
            && !node.children.isEmpty
            && depth < options.maxDepth
            && rect.width >= 10 && rect.height >= 10
        guard canOpen else {
            cells.append(TreemapCell(node: node, rect: rect, depth: depth, kind: .leaf, headerHeight: 0))
            return
        }
        let header = rect.width >= 56 && rect.height >= 40 ? options.headerHeight : 0
        cells.append(TreemapCell(node: node, rect: rect, depth: depth, kind: .container, headerHeight: header))
        var inner = rect.insetBy(dx: options.padding, dy: options.padding)
        inner.origin.y += header
        inner.size.height -= header
        layoutChildren(of: node, in: inner, depth: depth + 1, options: options, into: &cells)
    }

    /// Splits `rect` into rectangles with the given areas (descending order,
    /// summing to at most the area of `rect`).
    public static func squarify(_ areas: [Double], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: areas.count)
        var free = rect
        var start = 0
        while start < areas.count {
            let side = Double(min(free.width, free.height))
            guard side > 0 else { break }

            // Grow the row while its worst aspect ratio keeps improving.
            var end = start
            var sum = 0.0
            var largest = 0.0
            var smallest = Double.infinity
            var best = Double.infinity
            while end < areas.count {
                let area = max(areas[end], .leastNonzeroMagnitude)
                let newSum = sum + area
                let newLargest = max(largest, area)
                let newSmallest = min(smallest, area)
                let worst = max(
                    side * side * newLargest / (newSum * newSum),
                    newSum * newSum / (side * side * newSmallest))
                if end > start && worst > best { break }
                sum = newSum
                largest = newLargest
                smallest = newSmallest
                best = worst
                end += 1
            }

            let thickness = CGFloat(sum / side)
            if free.width >= free.height {
                var y = free.minY
                for index in start..<end {
                    let height = CGFloat(areas[index]) / thickness
                    result[index] = CGRect(x: free.minX, y: y, width: thickness, height: height)
                    y += height
                }
                free = CGRect(
                    x: free.minX + thickness, y: free.minY,
                    width: max(0, free.width - thickness), height: free.height)
            } else {
                var x = free.minX
                for index in start..<end {
                    let width = CGFloat(areas[index]) / thickness
                    result[index] = CGRect(x: x, y: free.minY, width: width, height: thickness)
                    x += width
                }
                free = CGRect(
                    x: free.minX, y: free.minY + thickness,
                    width: free.width, height: max(0, free.height - thickness))
            }
            start = end
        }
        return result
    }
}
