import AppKit
import Observation
import Sparkle

/// In-app updates with Sparkle. Checks the appcast (SUFeedURL in Info.plist) once a day and
/// offers new versions; installing one quits and relaunches LockedOut.
///
/// An update never installs during a locked block: LockedOut can't quit then, and replacing the
/// app restarts the background service. The install waits and runs once the block ends.
@MainActor @Observable
final class Updater: NSObject, SPUUpdaterDelegate {
    static let shared = Updater()

    private(set) var canCheckForUpdates = false
    /// An update is downloaded and waiting for a locked block to end.
    private(set) var waitingForBlockToEnd = false

    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    @ObservationIgnored private var pendingInstall: (() -> Void)?
    @ObservationIgnored private var waitTask: Task<Void, Never>?

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        controller.updater.addObserver(self, forKeyPath: "canCheckForUpdates", options: [.initial, .new], context: nil)
    }

    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let can = change?[.newKey] as? Bool ?? false
        Task { @MainActor in self.canCheckForUpdates = can }
    }

    /// Creates the updater, which starts the daily background checks.
    static func start() { _ = shared }

    func checkForUpdates() {
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    var automaticallyChecks: Bool {
        get { access(keyPath: \.automaticallyChecks); return controller.updater.automaticallyChecksForUpdates }
        set {
            withMutation(keyPath: \.automaticallyChecks) { controller.updater.automaticallyChecksForUpdates = newValue }
        }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    private var lockedBlockRunning: Bool { AppDelegate.model?.policy.isEnforced ?? false }

    // MARK: SPUUpdaterDelegate

    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                             untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        // Sparkle calls its delegate on the main thread.
        let installHandler = UncheckedBox(installHandler)
        return MainActor.assumeIsolated {
            guard lockedBlockRunning else { return false }
            pendingInstall = installHandler.value
            waitingForBlockToEnd = true
            let alert = NSAlert()
            alert.messageText = "Update Will Install After This Block"
            alert.informativeText = "LockedOut \(item.displayVersionString) is ready. It installs automatically when the locked block ends."
            alert.alertStyle = .informational
            NSApp.activate()
            alert.runModal()
            waitForBlockToEnd()
            return true
        }
    }

    private func waitForBlockToEnd() {
        waitTask?.cancel()
        waitTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15), tolerance: .seconds(5))
                guard let self, !self.lockedBlockRunning else { continue }
                let install = self.pendingInstall
                self.pendingInstall = nil
                self.waitingForBlockToEnd = false
                await AppDelegate.model?.flushSave()
                install?()
                return
            }
        }
    }
}

private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
