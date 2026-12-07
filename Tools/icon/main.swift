import AppKit

// Draws Yap's app icon into an .iconset folder: a dark tile with the island
// hanging from its top edge, the mint sound wave inside it.
// Usage: icon <output.iconset> [preview.png]

func draw(size: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        let s = size / 1024
        // macOS icon grid: the tile is 824 of 1024, centered.
        let tile = rect.insetBy(dx: 100 * s, dy: 100 * s)
        let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)

        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 24 * s
        shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
        shadow.set()
        NSColor(white: 0.1, alpha: 1).setFill()
        tilePath.fill()
        NSGraphicsContext.current?.restoreGraphicsState()

        NSGraphicsContext.current?.saveGraphicsState()
        tilePath.addClip()
        NSGradient(colors: [NSColor(white: 0.17, alpha: 1), NSColor(white: 0.06, alpha: 1)])?
            .draw(in: tile, angle: -90)

        // The island: flat against the top edge, round below, with small ears.
        let islandWidth = 520 * s
        let islandHeight = 330 * s
        let ear = 34 * s
        let radius = 150 * s
        let x0 = tile.midX - islandWidth / 2
        let x1 = tile.midX + islandWidth / 2
        let top = tile.maxY
        let bottom = top - islandHeight
        let island = NSBezierPath()
        island.move(to: CGPoint(x: x0 - ear, y: top))
        island.curve(to: CGPoint(x: x0, y: top - ear), controlPoint1: CGPoint(x: x0, y: top), controlPoint2: CGPoint(x: x0, y: top))
        island.line(to: CGPoint(x: x0, y: bottom + radius))
        island.curve(to: CGPoint(x: x0 + radius, y: bottom), controlPoint1: CGPoint(x: x0, y: bottom + radius * 0.45),
                     controlPoint2: CGPoint(x: x0 + radius * 0.45, y: bottom))
        island.line(to: CGPoint(x: x1 - radius, y: bottom))
        island.curve(to: CGPoint(x: x1, y: bottom + radius), controlPoint1: CGPoint(x: x1 - radius * 0.45, y: bottom),
                     controlPoint2: CGPoint(x: x1, y: bottom + radius * 0.45))
        island.line(to: CGPoint(x: x1, y: top - ear))
        island.curve(to: CGPoint(x: x1 + ear, y: top), controlPoint1: CGPoint(x: x1, y: top), controlPoint2: CGPoint(x: x1, y: top))
        island.close()
        NSColor.black.setFill()
        island.fill()

        // The sound wave: five bars, centered in the island.
        let levels: [CGFloat] = [0.38, 0.72, 1.0, 0.62, 0.32]
        let barWidth = 44 * s
        let gap = 30 * s
        let maxHeight = 190 * s
        let totalWidth = CGFloat(levels.count) * barWidth + CGFloat(levels.count - 1) * gap
        let centerY = bottom + islandHeight * 0.47
        let mint = NSColor(srgbRed: 0.45, green: 0.93, blue: 0.80, alpha: 1)
        for (i, level) in levels.enumerated() {
            let h = maxHeight * level
            let bar = CGRect(x: tile.midX - totalWidth / 2 + CGFloat(i) * (barWidth + gap), y: centerY - h / 2,
                             width: barWidth, height: h)
            mint.setFill()
            NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        }

        // A faint glow of the wave on the tile below the island.
        let glow = NSGradient(colors: [mint.withAlphaComponent(0.10), mint.withAlphaComponent(0)])
        glow?.draw(fromCenter: CGPoint(x: tile.midX, y: bottom), radius: 0,
                   toCenter: CGPoint(x: tile.midX, y: bottom), radius: 380 * s, options: [])
        NSGraphicsContext.current?.restoreGraphicsState()

        // Hairline edge.
        NSColor.white.withAlphaComponent(0.08).setStroke()
        tilePath.lineWidth = 2 * s
        tilePath.stroke()
        return true
    }
}

func png(_ image: NSImage, pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try png(draw(size: CGFloat(pixels)), pixels: pixels).write(to: output.appendingPathComponent(name))
    }
}
if CommandLine.arguments.count > 2 {
    try png(draw(size: 1024), pixels: 1024).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
