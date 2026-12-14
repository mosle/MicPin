import AppKit

/// Menu icon for a guard mode: a struck-out speaker for output, a struck-out mic for
/// input, both side by side when both are kept off. Template, so it follows the menu colour.
enum ModeIcon {
    static func image(_ mode: GuardMode) -> NSImage? {
        var names: [String] = []
        if mode.blocksOutput { names.append("speaker.slash.fill") }
        if mode.blocksInput { names.append("mic.slash.fill") }
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let symbols = names.compactMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        }
        guard !symbols.isEmpty else { return nil }
        let gap: CGFloat = 2
        let width = symbols.map(\.size.width).reduce(0, +) + gap * CGFloat(symbols.count - 1)
        let height = symbols.map(\.size.height).max() ?? 0
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for s in symbols {
                s.draw(in: NSRect(x: x, y: (height - s.size.height) / 2, width: s.size.width, height: s.size.height))
                x += s.size.width + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
