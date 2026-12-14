import AppKit

/// A waveform with two mirrored peaks (left/right) while Bluetooth output is stereo;
/// it collapses into a single peak after a drop to mono HFP. Faded when output isn't Bluetooth.
/// `input` adds a small mic in the bottom-right corner (default input is Bluetooth);
/// `alert` adds a small dot in the top-right corner (a guarded device keeps reconnecting).
enum StatusBadge {
    enum State { case stereo, mono, notBluetooth }

    private static let stereoBars: [(x: CGFloat, height: CGFloat)] = [
        (1.5, 6), (4.5, 12), (7.5, 4), (10.5, 4), (13.5, 12), (16.5, 6),
    ]
    private static let monoBars: [(x: CGFloat, height: CGFloat)] = [(5, 4), (9, 12), (13, 4)]

    static func image(_ state: State, input: Bool = false, alert: Bool = false) -> NSImage {
        let bars = state == .mono ? monoBars : stereoBars
        let width: CGFloat = state == .mono ? 2.4 : 1.8
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { bounds in
            NSColor.black.withAlphaComponent(state == .notBluetooth ? 0.4 : 1).set()
            // With the mic shown, the bars on its side are left out rather than clipped into stubs.
            for bar in bars where !(input && bar.x > 11.5) {
                let rect = NSRect(
                    x: bar.x - width / 2, y: bounds.midY - bar.height / 2, width: width, height: bar.height)
                NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
            }
            if input {
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(rect: NSRect(x: 11.5, y: 0, width: 7, height: 8.5)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.set()
                drawMic(x: 12.8, y: 0.3)
            }
            if alert {
                // Clear a ring around the dot so it reads apart from the bars.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 11.5, y: 9.5, width: 7, height: 7)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.set()
                NSBezierPath(ovalIn: NSRect(x: 13, y: 11, width: 4.5, height: 4.5)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// A mic capsule on a cup and stem, about 5×7 pt, with its lower-left corner at (x, y).
    private static func drawMic(x: CGFloat, y: CGFloat) {
        NSBezierPath(roundedRect: NSRect(x: x + 1.2, y: y + 2.6, width: 2.6, height: 4.4), xRadius: 1.3, yRadius: 1.3)
            .fill()
        let cup = NSBezierPath()
        cup.lineWidth = 1
        cup.appendArc(withCenter: NSPoint(x: x + 2.5, y: y + 4.2), radius: 2.3, startAngle: 200, endAngle: 340)
        cup.move(to: NSPoint(x: x + 2.5, y: y + 1.9))
        cup.line(to: NSPoint(x: x + 2.5, y: y + 0.4))
        cup.stroke()
    }
}
