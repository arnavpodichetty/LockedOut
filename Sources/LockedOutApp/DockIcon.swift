import AppKit

/// Shows an open lock in the Dock while nothing is blocked, and the app's own (locked) icon
/// during a block. Finder and Launchpad always show the locked icon from the app bundle.
@MainActor
enum DockIcon {
    private static var showingOpen = false
    private static let openIcon = render(symbol: "lock.open.fill")

    static func update(blocking: Bool) {
        let open = !blocking
        guard open != showingOpen else { return }
        showingOpen = open
        // nil puts back the icon from the app bundle.
        NSApp.applicationIconImage = open ? openIcon : nil
    }

    /// Draws the icon the same way scripts/make-icon.swift does, with a different lock glyph.
    private static func render(symbol: String) -> NSImage {
        NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { bounds in
            let s = bounds.width
            let inset = s * 0.1
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let radius = rect.width * 0.225
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSGradient(colors: [NSColor(calibratedWhite: 0.20, alpha: 1),
                                NSColor(calibratedWhite: 0.02, alpha: 1)])!.draw(in: path, angle: -90)
            NSColor(calibratedWhite: 1, alpha: 0.14).setStroke()
            let edge = NSBezierPath(roundedRect: rect.insetBy(dx: s * 0.003, dy: s * 0.003), xRadius: radius, yRadius: radius)
            edge.lineWidth = s * 0.006
            edge.stroke()
            let config = NSImage.SymbolConfiguration(pointSize: rect.width * 0.48, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let g = glyph.size
                glyph.draw(in: NSRect(x: rect.midX - g.width / 2, y: rect.midY - g.height / 2, width: g.width, height: g.height))
            }
            return true
        }
    }
}
