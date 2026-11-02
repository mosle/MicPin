import AppKit

/// A waveform with two mirrored peaks (left/right) while Bluetooth output is stereo;
/// it collapses into a single peak after a drop to mono HFP. Faded when output isn't Bluetooth.
enum StatusBadge {
    enum State { case stereo, mono, notBluetooth }

    private static let stereoBars: [(x: CGFloat, height: CGFloat)] = [
        (1.5, 6), (4.5, 12), (7.5, 4), (10.5, 4), (13.5, 12), (16.5, 6),
    ]
    private static let monoBars: [(x: CGFloat, height: CGFloat)] = [(5, 4), (9, 12), (13, 4)]

    static func image(_ state: State) -> NSImage {
        let bars = state == .mono ? monoBars : stereoBars
        let width: CGFloat = state == .mono ? 2.4 : 1.8
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { bounds in
            NSColor.black.withAlphaComponent(state == .notBluetooth ? 0.4 : 1).set()
            for bar in bars {
                let rect = NSRect(
                    x: bar.x - width / 2, y: bounds.midY - bar.height / 2, width: width, height: bar.height)
                NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
