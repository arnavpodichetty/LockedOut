import AppKit
import SwiftUI

/// A system-style HUD (like the volume/brightness overlay): material background, one SF
/// Symbol, one line of text. Doesn't take focus or mouse clicks, and fades out on its own.
@MainActor
final class HUDController {
    private var panel: NSPanel?
    private var host: NSHostingView<HUDView>?
    private var hideWork: DispatchWorkItem?
    /// Bumped on every show, so a fade-out that finishes late can't hide a newer HUD.
    private var generation = 0

    func show(symbol: String, message: String, duration: TimeInterval = 2.2) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        var view = HUDView(symbol: symbol, message: message)
        // The SwiftUI view sits inside a plain container, sized from an off-screen measurement.
        // As the panel's own content view it resizes the panel to fit itself, which changes
        // its safe area, which resizes it again: AppKit ends that loop by crashing the app.
        var size = NSHostingView(rootView: view).fittingSize
        if size.width > HUDView.maxWidth {
            // Too long for one line: wrap the text at a fixed width so all of it shows.
            view.wrapWidth = HUDView.maxTextWidth
            size = NSHostingView(rootView: view).fittingSize
        }
        if let host {
            host.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            let container = NSView()
            container.addSubview(host)
            panel.contentView = container
            self.host = host
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + frame.height * 0.16,
                                  width: size.width, height: size.height), display: true)
        }
        if let bounds = panel.contentView?.bounds { host?.frame = bounds }
        #if DEBUG
        if ProcessInfo.processInfo.environment["LOCKEDOUT_DEBUG_SIZING"] != nil {
            print("hud panel \(panel.frame.size) host \(host?.frame.size ?? .zero)"); fflush(stdout)
        }
        #endif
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
    /// Set when the message doesn't fit on one line: the text wraps at this width.
    var wrapWidth: CGFloat?

    static let maxWidth: CGFloat = 560
    /// maxWidth minus the outer padding (16), horizontal padding (40), symbol and spacing (~34).
    static let maxTextWidth: CGFloat = 470

    var body: some View {
        let content = HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if let wrapWidth {
                Text(message)
                    .font(.headline)
                    .multilineTextAlignment(.leading)
                    .frame(width: wrapWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(message)
                    .font(.headline)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)

        // A capsule for one line; a rounded rectangle once the text wraps.
        let shape = RoundedRectangle(cornerRadius: wrapWidth == nil ? 100 : 22, style: .continuous)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape).padding(8)
        } else {
            content.background(.regularMaterial, in: shape).padding(8)
        }
    }
}
