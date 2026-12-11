import AppKit
import SwiftUI

/// A system-style HUD (like the volume/brightness overlay): material background, one SF
/// Symbol, one line of text. Doesn't take focus or mouse clicks, and fades out on its own.
@MainActor
final class HUDController {
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    /// Bumped on every show, so a fade-out that finishes late can't hide a newer HUD.
    private var generation = 0

    func show(symbol: String, message: String, duration: TimeInterval = 2.2) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let host = NSHostingView(rootView: HUDView(symbol: symbol, message: message))
        panel.contentView = host
        let size = host.fittingSize
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + frame.height * 0.16,
                                  width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0 : 0.15
            panel.animator().alphaValue = 1
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])

        hideWork?.cancel()
        generation += 1
        let shown = generation
        let work = DispatchWorkItem { [weak self, weak panel] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0 : 0.4
                panel?.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    if self?.generation == shown { panel?.orderOut(nil) }
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return p
    }
}

struct HUDView: View {
    let symbol: String
    let message: String

    var body: some View {
        let content = HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message)
                .font(.headline)
                .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)

        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .capsule).padding(8)
        } else {
            content.background(.regularMaterial, in: Capsule()).padding(8)
        }
    }
}
