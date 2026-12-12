// Draws the app icon and writes it at every size the asset catalog needs.
// Usage: swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func draw(size: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let unit = CGFloat(size) / 1024
    context.scaleBy(x: unit, y: unit)

    // The rounded square of a macOS icon, with its margin.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.35))
    context.addPath(shape)
    context.setFillColor(color(0.07, 0.09, 0.16))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(shape)
    context.clip()
    let background = CGGradient(
        colorsSpace: space, colors: [color(0.13, 0.17, 0.30), color(0.05, 0.06, 0.12)] as CFArray,
        locations: [0, 1])!
    context.drawLinearGradient(
        background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // A small disk map: blocks sized like folders, in the colours of the app.
    let blue = color(0.27, 0.55, 0.90)
    let green = color(0.24, 0.68, 0.42)
    let amber = color(0.93, 0.62, 0.20)
    let purple = color(0.64, 0.46, 0.86)
    let grey = color(0.52, 0.55, 0.60)
    let blocks: [(CGRect, CGColor)] = [
        (CGRect(x: 170, y: 470, width: 330, height: 384), blue),
        (CGRect(x: 520, y: 620, width: 334, height: 234), purple),
        (CGRect(x: 520, y: 470, width: 190, height: 130), amber),
        (CGRect(x: 730, y: 470, width: 124, height: 130), grey),
        (CGRect(x: 170, y: 170, width: 220, height: 280), amber),
        (CGRect(x: 410, y: 300, width: 250, height: 150), green),
        (CGRect(x: 410, y: 170, width: 120, height: 110), grey),
        (CGRect(x: 550, y: 170, width: 110, height: 110), blue),
        (CGRect(x: 680, y: 170, width: 174, height: 280), green),
    ]
    for (rect, fill) in blocks {
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 26, cornerHeight: 26, transform: nil))
        context.setFillColor(fill.copy(alpha: 0.42)!)
        context.fillPath()
    }

    // The ring of the disk gauge over it: mostly full, the free part in green.
    let center = CGPoint(x: 512, y: 512)
    context.setLineWidth(84)
    context.setLineCap(.round)
    context.setStrokeColor(color(0.05, 0.06, 0.12, 0.55))
    context.addArc(center: center, radius: 236, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
    context.strokePath()
    context.setShadow(offset: .zero, blur: 30, color: color(1, 1, 1, 0.30))
    context.setStrokeColor(color(1, 1, 1))
    context.addArc(center: center, radius: 236, startAngle: .pi / 2, endAngle: .pi * 0.92, clockwise: true)
    context.strokePath()
    context.setShadow(offset: .zero, blur: 30, color: color(0.24, 0.85, 0.50, 0.6))
    context.setStrokeColor(color(0.30, 0.85, 0.52))
    context.addArc(center: center, radius: 236, startAngle: .pi * 0.78, endAngle: .pi * 0.64, clockwise: true)
    context.strokePath()
    context.restoreGState()

    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    return image.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try draw(size: points * scale).write(to: output.appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appendingPathComponent("Contents.json"))
