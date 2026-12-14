import AppKit

// Renders the DMG window background (540×380 pt) at 1x and 2x: an arrow from the app's
// icon slot to the Applications slot, with a one-line hint. The arrow sits at y = 180 from
// the top; Scripts/make-dmg.sh positions the icons at y = 135 because Finder draws an icon
// about 45 pt below the position it is given.
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-dmg-background <output-dir>\n".utf8))
    exit(64)
}
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let size = NSSize(width: 540, height: 380)
// Finder places icon centres from the top-left; AppKit draws from the bottom-left.
let iconY: CGFloat = 380 - 180
let appX: CGFloat = 140
let applicationsX: CGFloat = 400

func render(scale: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    NSGradient(
        starting: NSColor(calibratedWhite: 0.98, alpha: 1),
        ending: NSColor(calibratedWhite: 0.92, alpha: 1)
    )!.draw(in: NSRect(origin: .zero, size: size), angle: -90)

    // Arrow between the two icons, clear of their 128 pt frames and labels.
    // One opaque outline: a shaft and head drawn separately show a seam where they overlap.
    NSColor(calibratedRed: 0.36, green: 0.52, blue: 0.90, alpha: 1).set()
    let startX = appX + 80, tipX = applicationsX - 80
    let half: CGFloat = 2.5, headHalf: CGFloat = 12, headLength: CGFloat = 20
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: startX, y: iconY - half))
    arrow.line(to: NSPoint(x: tipX - headLength, y: iconY - half))
    arrow.line(to: NSPoint(x: tipX - headLength, y: iconY - headHalf))
    arrow.line(to: NSPoint(x: tipX, y: iconY))
    arrow.line(to: NSPoint(x: tipX - headLength, y: iconY + headHalf))
    arrow.line(to: NSPoint(x: tipX - headLength, y: iconY + half))
    arrow.line(to: NSPoint(x: startX, y: iconY + half))
    arrow.appendArc(withCenter: NSPoint(x: startX, y: iconY), radius: half, startAngle: 90, endAngle: 270)
    arrow.close()
    arrow.fill()

    let hint = "Drag MicPin to Applications" as NSString
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: NSColor(calibratedWhite: 0.30, alpha: 1),
    ]
    let textSize = hint.size(withAttributes: attrs)
    hint.draw(at: NSPoint(x: (size.width - textSize.width) / 2, y: 70), withAttributes: attrs)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try render(scale: 1).write(to: outDir.appendingPathComponent("background.png"))
try render(scale: 2).write(to: outDir.appendingPathComponent("background@2x.png"))
