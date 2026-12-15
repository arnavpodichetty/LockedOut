import AppKit
import SwiftUI

/// SwiftUI's hosting view can get stuck recomputing a window's minimum size from its content
/// during a layout pass: each recompute marks the window as needing another pass, until AppKit
/// gives up and crashes the app ("more Update Constraints in Window passes than there are views
/// in the window"). These turn that off for one window and set its limits on the window itself.
@MainActor private protocol HostingSizing: AnyObject {
    var sizingOptions: NSHostingSizingOptions { get set }
}
extension NSHostingView: HostingSizing {}

extension View {
    /// Keeps this view's window at the size SwiftUI first gave it, owned by AppKit from then on.
    /// For fixed-size windows (`.windowResizability(.contentSize)`).
    func windowFixedSize() -> some View {
        background(WindowLimits())
    }
}

private struct WindowLimits: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private var observer: NSObjectProtocol?
        private var fixedSize: NSSize?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            // Let SwiftUI size the window once, then take over.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, window === self.window else { return }
                self.apply(to: window)
            }
            // SwiftUI may reapply its sizing when the window is shown again; undo it each time.
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self] note in
                guard let w = note.object as? NSWindow else { return }
                MainActor.assumeIsolated { self?.apply(to: w) }
            }
        }

        private func apply(to window: NSWindow) {
            if let host = window.contentView as? any HostingSizing, !host.sizingOptions.isEmpty {
                host.sizingOptions = []
            }
            let size = fixedSize ?? window.contentRect(forFrameRect: window.frame).size
            fixedSize = size
            window.contentMinSize = size
            window.contentMaxSize = size
            window.styleMask.remove(.resizable)
            #if DEBUG
            if ProcessInfo.processInfo.environment["LOCKEDOUT_DEBUG_SIZING"] != nil {
                let opts = (window.contentView as? any HostingSizing)?.sizingOptions.rawValue ?? -1
                print("windowLimits \(window.title): sizingOptions=\(opts) min=\(window.contentMinSize) max=\(window.contentMaxSize) frame=\(window.frame.size)")
                fflush(stdout)
            }
            #endif
        }
    }
}
