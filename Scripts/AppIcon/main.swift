import AppKit

// Renders the app icon into an .iconset directory: swiftc this file together with StatusBadge.swift.
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon <output.iconset>\n".utf8))
    exit(64)
}
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 1024, height: 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // macOS icon grid: 824pt body centered on a 1024pt canvas.
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
    NSGradient(
        starting: NSColor(calibratedRed: 0.36, green: 0.30, blue: 0.95, alpha: 1),
        ending: NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.92, alpha: 1)
    )!.draw(in: shape, angle: -60)

    let glyph = StatusBadge.image(.stereo)
    let white = NSImage(size: glyph.size, flipped: false) { r in
        glyph.draw(in: r)
        NSColor.white.set()
        r.fill(using: .sourceAtop)
        return true
    }
    let w: CGFloat = 600
    let h = w * glyph.size.height / glyph.size.width
    white.draw(in: NSRect(x: (1024 - w) / 2, y: (1024 - h) / 2, width: w, height: h))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try render(pixels: size).write(to: outDir.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(pixels: size * 2).write(to: outDir.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
