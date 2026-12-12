import DiskCore
import SwiftUI

// MARK: - Welcome

struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            DecorativeMap()
                .opacity(0.13)
                .mask(
                    RadialGradient(
                        colors: [.clear, .black], center: .center, startRadius: 220, endRadius: 760))
                .ignoresSafeArea()

            VStack(spacing: 30) {
                HStack(alignment: .center, spacing: 44) {
                    if let volume = model.volume {
                        DiskRing(volume: volume)
                            .frame(width: 250, height: 250)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        Text("See what fills your disk")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                        Text("DiskRescue maps every folder by size and shows what is safe to remove. Nothing is deleted without your review, and everything goes to the Trash.")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            model.scan("/")
                        } label: {
                            Label("Scan Whole Disk", systemImage: "sparkle.magnifyingglass")
                                .font(.title3.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.extraLarge)
                        .keyboardShortcut(.defaultAction)
                        .padding(.top, 4)
                        HStack(spacing: 10) {
                            Button("Scan Home Folder") { model.scan(NSHomeDirectory()) }
                            Button("Choose Folder…") { model.chooseFolderAndScan() }
                        }
                    }
                    .frame(maxWidth: 430, alignment: .leading)
                }

                HStack(alignment: .top, spacing: 12) {
                    FeatureTile(
                        symbol: "square.grid.3x3.square", color: MapCategory.userFiles.color,
                        title: L("Disk map"), text: L("Every folder drawn by size and coloured by how safe it is to remove."))
                    FeatureTile(
                        symbol: "sparkles", color: MapCategory.safe.color,
                        title: L("Cleanup"), text: L("Caches and logs that apps rebuild, removed in one step."))
                    FeatureTile(
                        symbol: "folder.badge.gearshape", color: MapCategory.appData.color,
                        title: L("Desktop and Documents"), text: L("Your folders by type and age, with the usual clutter picked out."))
                    FeatureTile(
                        symbol: "app.badge.checkmark", color: MapCategory.applications.color,
                        title: L("Apps"), text: L("Uninstall apps together with what they left behind."))
                    FeatureTile(
                        symbol: "doc.on.doc", color: Color(red: 0.20, green: 0.72, blue: 0.78),
                        title: L("Duplicates"), text: L("Identical files merged so they stop taking space twice."))
                }
                .frame(maxWidth: 1040)

                if !model.hasFullDiskAccess {
                    FullDiskAccessNotice()
                        .frame(maxWidth: 720)
                }
            }
            .padding(36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

/// Used and free space of the startup disk as a ring.
private struct DiskRing: View {
    let volume: VolumeInfo
    @State private var shown = 0.0

    var body: some View {
        let fraction = volume.total > 0 ? Double(volume.used) / Double(volume.total) : 0
        let tint: [Color] = fraction > 0.9
            ? [Color(red: 0.93, green: 0.45, blue: 0.20), Color(red: 0.86, green: 0.24, blue: 0.24)]
            : [Color(red: 0.27, green: 0.55, blue: 0.90), Color(red: 0.64, green: 0.46, blue: 0.86)]
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: 26)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(
                    AngularGradient(colors: tint + [tint[0]], center: .center),
                    style: StrokeStyle(lineWidth: 26, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: tint[1].opacity(0.45), radius: 10)
            VStack(spacing: 2) {
                Text(verbatim: formatBytes(volume.available))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("free")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text(verbatim: L("%@ used of %@", formatBytes(volume.used), formatBytes(volume.total)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
        }
        .padding(13)
        .onAppear {
            withAnimation(.easeOut(duration: 0.9)) { shown = fraction }
        }
    }
}

private struct FeatureTile: View {
    let symbol: String
    let color: Color
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 10))
            Text(verbatim: title)
                .font(.headline)
            Text(verbatim: text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary))
    }
}

/// A made-up treemap used as background art.
private struct DecorativeMap: View {
    private static let weights: [Double] = [
        34, 21, 18, 13, 11, 9, 8, 8, 6, 6, 5, 5, 4, 4, 4, 3, 3, 3, 3, 2, 2, 2, 2, 2, 2, 1.5, 1.5, 1.5, 1, 1, 1, 1, 1,
    ]

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let scale = Double(size.width * size.height) / Self.weights.reduce(0, +)
            let rects = Treemap.squarify(Self.weights.map { $0 * scale }, in: bounds)
            let colors = MapCategory.allCases.map(\.color)
            for (index, rect) in rects.enumerated() {
                let color = colors[(index * 7 + index / 3) % colors.count]
                context.fill(
                    Path(roundedRect: rect.insetBy(dx: 2, dy: 2), cornerRadius: 5), with: .color(color))
            }
        }
    }
}

struct FullDiskAccessNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("Full Disk Access is off")
                    .font(.headline)
                Text("Without it macOS hides some folders (Mail, Photos, other apps' data) and they will be missing from the map. Turn it on for DiskRescue in System Settings, then scan again.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open System Settings") { model.openFullDiskAccessSettings() }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}
