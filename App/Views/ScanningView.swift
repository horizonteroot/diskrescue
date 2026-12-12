import DiskCore
import SwiftUI

/// Live view of a scan: a sunburst that fills up as folders are read, with
/// the biggest ones named beside it.
struct ScanningView: View {
    @Environment(AppModel.self) private var model
    @State private var palette = FolderPalette()

    var body: some View {
        // On a whole-disk scan nearly everything hangs from the home folder,
        // so colours are told apart three levels down.
        let _ = palette.depth = model.scanPath == "/" ? 3 : 1
        let progress = model.progress
        // A whole-disk scan can be measured against what the disk reports as used.
        let expected = model.scanPath == "/" ? model.volume?.used : nil
        let fraction = expected.map { min(1, Double(progress.bytes) / Double(max(1, $0))) }
        let largest = progress.topFolders.first?.bytes ?? 1

        ZStack {
            RadialGradient(
                colors: [Color(red: 0.16, green: 0.20, blue: 0.42).opacity(0.55), .clear],
                center: UnitPoint(x: 0.36, y: 0.5), startRadius: 20, endRadius: 620
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                Text(verbatim: model.scanPath == "/" ? L("Scanning the whole disk…") : L("Scanning %@…", (model.scanPath as NSString).lastPathComponent))
                    .font(.system(size: 28, weight: .bold, design: .rounded))

                HStack(alignment: .center, spacing: 40) {
                    ZStack {
                        LiveSunburst(folders: progress.folders, fullCircle: expected, palette: palette)
                        VStack(spacing: 2) {
                            Text(verbatim: formatBytes(progress.bytes))
                                .font(.system(size: 38, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .animation(.easeOut(duration: 0.2), value: progress.bytes)
                            Text(verbatim: L("%@ files scanned", formatCount(progress.files)))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            if let fraction {
                                Text(verbatim: fraction.formatted(.percent.precision(.fractionLength(0))))
                                    .font(.title2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 2)
                            }
                        }
                    }
                    .frame(width: 470, height: 470)

                    VStack(alignment: .leading, spacing: 11) {
                        Text("Largest folders so far")
                            .font(.headline)
                        ForEach(progress.topFolders) { folder in
                            let color = palette.color(for: folder.name)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(color)
                                        .frame(width: 9, height: 9)
                                        .shadow(color: color, radius: 4)
                                    Text(verbatim: shortName(folder.name))
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                    Spacer()
                                    Text(verbatim: formatBytes(folder.bytes))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                .font(.callout)
                                GeometryReader { geometry in
                                    Capsule()
                                        .fill(LinearGradient(colors: [color.opacity(0.55), color], startPoint: .leading, endPoint: .trailing))
                                        .frame(width: max(4, geometry.size.width * CGFloat(folder.bytes) / CGFloat(max(1, largest))))
                                        .shadow(color: color.opacity(0.6), radius: 5)
                                }
                                .frame(height: 7)
                            }
                            .transition(.opacity)
                        }
                        if progress.topFolders.isEmpty {
                            Text("Reading the first folders…")
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .animation(.easeOut(duration: 0.3), value: progress.topFolders.map(\.id))
                    .padding(18)
                    .frame(width: 400, height: 400, alignment: .topLeading)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.08)))
                }

                Text(verbatim: progress.currentPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 700)
                Button("Cancel") { model.cancelScan() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.06, green: 0.07, blue: 0.11))
        .environment(\.colorScheme, .dark)
    }

    private func shortName(_ path: String) -> String {
        path.split(separator: "/").suffix(2).joined(separator: " › ")
    }
}

/// Gives every top-level folder its own colour, in order of appearance, so
/// the chart and the list beside it agree.
final class FolderPalette {
    /// How many path components make up a colour group.
    var depth = 1
    private var indexes: [String: Int] = [:]

    private static let hues: [Double] = [0.60, 0.08, 0.78, 0.40, 0.52, 0.95, 0.15, 0.68, 0.33, 0.88]

    func hue(forGroup name: String) -> Double {
        if let index = indexes[name] { return Self.hues[index % Self.hues.count] }
        indexes[name] = indexes.count
        return Self.hues[(indexes.count - 1) % Self.hues.count]
    }

    func color(for path: String) -> Color {
        let group = path.split(separator: "/").prefix(depth).joined(separator: "/")
        return Color(hue: hue(forGroup: group), saturation: 0.72, brightness: 0.95)
    }
}

/// A sunburst drawn from the scanner's running totals. The inner ring is
/// the top-level folders and each ring outwards goes one level deeper.
/// Values ease towards their targets every frame, so it grows smoothly
/// between the scanner's updates.
private struct LiveSunburst: View {
    let folders: [DiskScanner.Progress.Folder]
    /// Bytes a full turn stands for; nil to always fill the circle.
    let fullCircle: Int64?
    let palette: FolderPalette

    @State private var animator = SunburstAnimator()

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                animator.step(towards: folders, at: time)
                draw(in: &context, size: size, time: time)
            }
        }
    }

    private struct Arc {
        let start: Double
        let end: Double
        let level: Int
        let hue: Double
        let shade: Double
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: Double) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) / 2 - 22
        let rings: [(inner: CGFloat, outer: CGFloat)] = [
            (radius * 0.50, radius * 0.67), (radius * 0.69, radius * 0.84), (radius * 0.86, radius * 0.97),
        ]
        let total = animator.total
        let turn = max(Double(fullCircle ?? 0), total, 1)
        let filled = total / turn
        // Without a known total the chart always closes the circle and
        // turns slowly instead.
        let offset = -Double.pi / 2 + (fullCircle == nil ? time * 0.25 : 0)

        // Track for the part of the disk not read yet.
        for ring in rings {
            context.stroke(
                Path(ellipseIn: circle(center, (ring.inner + ring.outer) / 2)),
                with: .color(.white.opacity(0.045)), lineWidth: ring.outer - ring.inner)
        }

        let arcs = makeArcs(turn: turn)
        func path(_ arc: Arc) -> Path {
            let ring = rings[arc.level]
            let gap = min(0.006, (arc.end - arc.start) / 4)
            var path = Path()
            path.addArc(center: center, radius: ring.outer, startAngle: .radians(offset + arc.start + gap), endAngle: .radians(offset + arc.end - gap), clockwise: false)
            path.addArc(center: center, radius: ring.inner, startAngle: .radians(offset + arc.end - gap), endAngle: .radians(offset + arc.start + gap), clockwise: true)
            path.closeSubpath()
            return path
        }
        func color(_ arc: Arc) -> Color {
            Color(
                hue: arc.hue, saturation: 0.78 - 0.16 * Double(arc.level) - 0.18 * arc.shade,
                brightness: 0.80 + 0.07 * Double(arc.level) + 0.13 * arc.shade)
        }

        // Soft glow under the inner ring.
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 18))
            for arc in arcs where arc.level == 0 {
                layer.fill(path(arc), with: .color(color(arc).opacity(0.55)))
            }
        }
        for arc in arcs {
            let breathing = 0.90 + 0.10 * sin(time * 1.6 + arc.start * 3)
            context.fill(path(arc), with: .color(color(arc).opacity(breathing)))
        }

        // Bright head at the edge where the chart is growing, with a tail.
        if fullCircle != nil, filled < 0.999 {
            let head = offset + filled * 2 * .pi
            let mid = (rings[0].inner + rings[2].outer) / 2
            for step in 0..<24 {
                let angle = head - Double(step) * 0.012
                guard angle > offset else { break }
                let point = CGPoint(x: center.x + cos(angle) * mid, y: center.y + sin(angle) * mid)
                let length = rings[2].outer - rings[0].inner
                var line = Path()
                line.move(to: CGPoint(x: point.x - cos(angle) * length / 2, y: point.y - sin(angle) * length / 2))
                line.addLine(to: CGPoint(x: point.x + cos(angle) * length / 2, y: point.y + sin(angle) * length / 2))
                context.stroke(line, with: .color(.white.opacity(0.35 * (1 - Double(step) / 24))), lineWidth: 2)
            }
        }

        // Orbiting sparks on the rim.
        for index in 0..<46 {
            let seed = Double(index) * 12.9898
            let speed = 0.10 + 0.22 * abs(sin(seed))
            let angle = seed + time * speed * (index.isMultiple(of: 2) ? 1 : -1)
            let distance = radius + 6 + 12 * abs(sin(seed * 1.7))
            let twinkle = 0.25 + 0.75 * abs(sin(time * (0.8 + abs(cos(seed))) + seed))
            let side = 1.2 + 1.8 * abs(cos(seed * 2.3))
            let point = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)),
                with: .color(.white.opacity(0.5 * twinkle)))
        }

        // Pulsing halo around the centre.
        let pulse = 0.5 + 0.5 * sin(time * 2.2)
        context.stroke(
            Path(ellipseIn: circle(center, rings[0].inner - 8)),
            with: .color(Color(hue: 0.60, saturation: 0.6, brightness: 1).opacity(0.10 + 0.14 * pulse)),
            lineWidth: 2 + 2 * pulse)
    }

    private func circle(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    }

    /// Lays the folders out ring by ring; children sit inside their parent's span.
    private func makeArcs(turn: Double) -> [Arc] {
        struct Entry {
            var value = 0.0
            var children: [String: Entry] = [:]
        }
        var tree = Entry()
        for (name, value) in animator.values where value > 0 {
            let parts = name.split(separator: "/", maxSplits: 2).map(String.init)
            tree.value += value
            tree.children[parts[0], default: Entry()].value += value
            if parts.count > 1 {
                tree.children[parts[0]]!.children[parts[1], default: Entry()].value += value
                if parts.count > 2 {
                    tree.children[parts[0]]!.children[parts[1]]!.children[parts[2], default: Entry()].value += value
                }
            }
        }

        var arcs: [Arc] = []
        let minimum = 0.004
        let colourLevel = palette.depth - 1
        /// Colour of an entry: its own group's, or its largest child's when
        /// it sits above the level where colours are assigned.
        func hue(of entry: Entry, path: String, level: Int, inherited: Double) -> Double {
            if level > colourLevel { return inherited }
            if level == colourLevel { return palette.hue(forGroup: path) }
            guard let largest = entry.children.max(by: { $0.value.value < $1.value.value }) else {
                return palette.hue(forGroup: path)
            }
            return hue(of: largest.value, path: path + "/" + largest.key, level: level + 1, inherited: inherited)
        }
        func place(_ entry: Entry, path: String, from start: Double, level: Int, inherited: Double) {
            guard level < 3 else { return }
            var angle = start
            let sorted = entry.children.sorted { $0.value.value > $1.value.value }
            for (index, child) in sorted.enumerated() {
                let span = child.value.value / turn * 2 * .pi
                defer { angle += span }
                guard span >= minimum else { continue }
                let childPath = path.isEmpty ? child.key : path + "/" + child.key
                let childHue = hue(of: child.value, path: childPath, level: level, inherited: inherited)
                arcs.append(
                    Arc(start: angle, end: angle + span, level: level, hue: childHue, shade: Double(index % 4) / 3))
                place(child.value, path: childPath, from: angle, level: level + 1, inherited: childHue)
            }
        }
        place(tree, path: "", from: 0, level: 0, inherited: 0)
        return arcs
    }
}

/// Holds the values the sunburst is currently showing and moves them
/// towards the scanner's latest totals a little every frame.
private final class SunburstAnimator {
    private(set) var values: [String: Double] = [:]
    private var lastStep = 0.0

    var total: Double { values.values.reduce(0, +) }

    func step(towards folders: [DiskScanner.Progress.Folder], at time: Double) {
        let elapsed = lastStep == 0 ? 1.0 / 60 : min(0.1, time - lastStep)
        lastStep = time
        let blend = 1 - exp(-elapsed * 7)
        if folders.isEmpty {
            values.removeAll()
            return
        }
        for folder in folders {
            let shown = values[folder.name] ?? 0
            values[folder.name] = shown + (Double(folder.bytes) - shown) * blend
        }
    }
}
