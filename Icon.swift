// Render each icon size directly into an sRGB bitmap. No display or running app required.
import AppKit

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: r, yRadius: r)
}

func paint(_ path: NSBezierPath, _ colors: [Int], angle: CGFloat = 90) {
    NSGradient(colors: colors.map { color($0) })!.draw(in: path, angle: angle)
}

func shadow(_ path: NSBezierPath, blur: CGFloat, drop: CGFloat, tint: NSColor) {
    NSGraphicsContext.saveGraphicsState()
    let style = NSShadow()
    style.shadowColor = tint
    style.shadowBlurRadius = blur
    style.shadowOffset = NSSize(width: 0, height: -drop)
    style.set()
    tint.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
}

func drawIcon(pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics
    let scale = CGFloat(pixels) / 1024
    let ctx = graphics.cgContext
    ctx.scaleBy(x: scale, y: scale)
    let small = pixels <= 32

    // The rim catches light along the upper edge of the enclosure.
    let body = box(100, 100, 824, 824, 188)
    shadow(body, blur: 22 * scale, drop: 15 * scale, tint: color(0x00102F, 0.54))
    paint(body, [0x061329, 0x142D4A, 0x184B69, 0x79D8EC])
    paint(box(110, 110, 804, 803, 179), [0x061127, 0x102744, 0x124060])
    let lid = box(109, 244, 806, 672, 177)
    shadow(lid, blur: 17 * scale, drop: 14 * scale, tint: color(0x000411, 0.8))
    paint(lid, [0x085981, 0x0AA5BB, 0xABF7FF], angle: 73)
    paint(box(117, 255, 790, 650, 169), [0x0B285B, 0x085385, 0x007E9B, 0x22BDD0], angle: 60)
    if !small {
        for i in 0..<5 {
            let vent = box(261 + CGFloat(i) * 39, 158, 19, 47, 9)
            paint(vent, [0x245172, 0x050E21, 0x020A19])
        }
    }

    // Parallel transfer arrows. Rotate around the centre of the lid for the return path.
    for isReturn in [false, true] {
        ctx.saveGState()
        if isReturn {
            ctx.translateBy(x: 1024, y: 1160)
            ctx.rotate(by: .pi)
        }
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: 295, y: 680))
        arrow.line(to: NSPoint(x: 729, y: 680))
        arrow.move(to: NSPoint(x: 615, y: 794))
        arrow.line(to: NSPoint(x: 729, y: 680))
        arrow.line(to: NSPoint(x: 615, y: 566))
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.lineWidth = small ? 96 : 82
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 13 * scale,
                      color: color(0x03132E, 0.46).cgColor)
        color(isReturn ? 0x73F4EF : 0xF4FFFF).setStroke()
        arrow.stroke()
        ctx.restoreGState()
    }
    let led = small ? box(597, 143, 172, 78, 39) : box(649, 158, 111, 47, 24)
    shadow(led, blur: 22 * scale, drop: 0, tint: color(0x2AFFAD, 0.93))
    paint(led, [0x1CE398, 0xA2FFD7])
    return bitmap.representation(using: .png, properties: [:])!
}

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let name = "icon_\(size)x\(size)\(factor == 1 ? "" : "@2x").png"
        try drawIcon(pixels: size * factor).write(to: destination.appendingPathComponent(name))
    }
}
