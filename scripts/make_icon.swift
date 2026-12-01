// Draws the app icon into an .iconset folder: swift make_icon.swift <out.iconset>
// The source-control glyph (trunk into a bottom ring, branch ring curving back in) on a colored tile.
import AppKit

let out = CommandLine.arguments[1]
if !out.hasSuffix(".png") { try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func draw(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Tile: macOS icon grid (about 80% of the canvas), with a soft drop shadow.
    let inset = s * 0.1
    let tile = NSRect(x: inset, y: inset * 1.15, width: s - 2 * inset, height: s - 2 * inset)
    let radius = tile.width * 0.225
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    rgb(30, 20, 60).setFill()
    tilePath.fill()
    ctx.restoreGState()

    // Background: deep indigo → violet → teal diagonal.
    NSGradient(colors: [rgb(38, 24, 92), rgb(92, 44, 168), rgb(18, 140, 170)], atLocations: [0, 0.5, 1],
               colorSpace: .sRGB)!.draw(in: tilePath, angle: -50)
    // Glow behind the branch ring, plus a top sheen.
    ctx.saveGState()
    tilePath.addClip()
    let u = tile.width / 10
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: tile.minX + x * u, y: tile.minY + y * u) }
    let glowCenter = p(6.4, 6.9)
    NSGradient(colors: [rgb(255, 140, 90, 0.55), rgb(255, 140, 90, 0)])!
        .draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: u * 3.6, options: [])
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    ctx.restoreGState()
    // Hairline inner border.
    rgb(255, 255, 255, 0.18).setStroke()
    let border = NSBezierPath(roundedRect: tile.insetBy(dx: s * 0.003, dy: s * 0.003), xRadius: radius, yRadius: radius)
    border.lineWidth = max(1, s * 0.004)
    border.stroke()

    // Glyph geometry (10-unit grid inside the tile).
    let stroke = u * 0.62
    let ringR = u * 0.92
    let trunkX: CGFloat = 3.7
    let bottomRing = p(trunkX, 2.75)
    let branchRing = p(6.45, 7.0)
    let joinY: CGFloat = 4.35

    func strokePath(_ path: NSBezierPath, colors: [NSColor], angle: CGFloat) {
        path.lineWidth = stroke
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        // Gradient stroke: clip to the stroked outline, then fill a gradient.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.006), blur: s * 0.015, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(path.cgPath)
        ctx.setLineWidth(stroke)
        ctx.setLineCap(.round)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        NSGradient(colors: colors)!.draw(in: tile, angle: angle)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // Branch: curve from the top-right ring down into the trunk (warm coral → amber).
    let branch = NSBezierPath()
    branch.move(to: NSPoint(x: branchRing.x, y: branchRing.y - ringR))
    branch.curve(to: p(trunkX, joinY - 0.15),
                 controlPoint1: NSPoint(x: branchRing.x, y: p(0, 4.9).y),
                 controlPoint2: p(trunkX + 0.2, 5.0))
    strokePath(branch, colors: [rgb(255, 196, 92), rgb(255, 104, 120)], angle: -90)
    strokePath(NSBezierPath(ovalIn: NSRect(x: branchRing.x - ringR, y: branchRing.y - ringR, width: ringR * 2, height: ringR * 2)),
               colors: [rgb(255, 214, 110), rgb(255, 120, 110)], angle: -90)

    // Trunk: straight line down into the bottom ring (white → mint).
    let trunk = NSBezierPath()
    trunk.move(to: p(trunkX, 8.0))
    trunk.line(to: NSPoint(x: bottomRing.x, y: bottomRing.y + ringR))
    strokePath(trunk, colors: [rgb(255, 255, 255), rgb(150, 245, 220)], angle: -90)
    strokePath(NSBezierPath(ovalIn: NSRect(x: bottomRing.x - ringR, y: bottomRing.y - ringR, width: ringR * 2, height: ringR * 2)),
               colors: [rgb(160, 248, 224), rgb(90, 220, 200)], angle: -90)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

if out.hasSuffix(".png") {
    try! draw(size: 1024).write(to: URL(fileURLWithPath: out))   // single preview image
} else {
    for base in [16, 32, 128, 256, 512] {
        try! draw(size: base).write(to: URL(fileURLWithPath: "\(out)/icon_\(base)x\(base).png"))
        try! draw(size: base * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(base)x\(base)@2x.png"))
    }
}
