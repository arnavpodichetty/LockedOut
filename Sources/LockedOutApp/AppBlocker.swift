import AppKit
import LockedOutCore
import os

private let log = Logger(subsystem: LockedOutIdentifiers.appBundleID, category: "blocker")

/// The primary, event-driven app blocker. Reacts to NSWorkspace launch/activate
/// notifications (no polling) and sweeps all running apps when a block starts or the Mac wakes.
@MainActor
final class AppBlocker {
    private var policy = ActivePolicy()
    private var inFlight: Set<pid_t> = []
    private var lastHUD: [String: Date] = [:]
    private var observers: [NSObjectProtocol] = []
    private var paused = false
    let hud = HUDController()
    var showHUD = true
    var onBlocked: (() -> Void)?

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            // macOS relaunches some apps in the background on its own (Messages does on incoming
            // iMessages). Close those quietly; show the HUD only when the app comes to the front.
            let isLaunch = name == NSWorkspace.didLaunchApplicationNotification
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let self, let app else { return }
                    self.check(app, showHUD: !isLaunch || app.isActive)
                }
            })
        }
        observers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                if let pid { self?.inFlight.remove(pid) }
            }
        })
        // Fast user switching: nothing of ours is on screen while the session is inactive.
        observers.append(nc.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paused = true }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.paused = false
                self?.sweep()
            }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        })
    }

    func update(policy newPolicy: ActivePolicy) {
        let changed = newPolicy != policy
        policy = newPolicy
        if changed { sweep() }
    }

    /// Checks every running app (block start, wake, session switch).
    func sweep() {
        guard !paused, policy.isActive else { return }
        for app in NSWorkspace.shared.runningApplications {
            check(app, showHUD: app.isActive)
        }
    }

    func identity(of app: NSRunningApplication) -> AppIdentity {
        AppIdentity(name: app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "App",
                    bundleID: app.bundleIdentifier, path: app.bundleURL?.path)
    }

    private func check(_ app: NSRunningApplication, showHUD: Bool) {
        guard !paused, policy.isActive, !app.isTerminated, app.processIdentifier > 1, app.processIdentifier != getpid() else { return }
        guard let match = policy.appBlock(for: identity(of: app)) else { return }
        block(app, match: match, showHUD: showHUD)
    }

    private func block(_ app: NSRunningApplication, match: AppBlockMatch, showHUD: Bool) {
        let pid = app.processIdentifier
        let name = app.localizedName ?? match.rule.displayName
        if showHUD { presentHUD(name: name, until: match.until) }
        guard !inFlight.contains(pid) else { return }
        inFlight.insert(pid)
        onBlocked?()
        log.notice("Blocking \(name, privacy: .public) (\(match.method.rawValue, privacy: .public))")

        app.hide()   // get it off screen while it quits
        switch match.method {
        case .close:
            app.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.finishBlocking(app, pid: pid)
            }
        case .kill:
            kill(pid, SIGTERM)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.finishBlocking(app, pid: pid)
            }
        }
        if match.includeBackgroundProcesses, let bundlePath = app.bundleURL?.path {
            terminateHelpers(inBundle: bundlePath, except: pid, identity: identity(of: app))
        }
    }

    private func finishBlocking(_ app: NSRunningApplication, pid: pid_t) {
        guard !app.isTerminated, inFlight.remove(pid) != nil, !paused,
              policy.appBlock(for: identity(of: app)) != nil else { return }
        app.forceTerminate()
    }

    /// Ends the app's own helper processes (inside its bundle), off the main actor.
    private func terminateHelpers(inBundle bundlePath: String, except mainPID: pid_t, identity: AppIdentity) {
        Task {
            let helpers = await Task.detached(priority: .utility) {
                ProcessScanner().scan(uid: getuid()).filter { $0.appPath == bundlePath && $0.pid != mainPID }
            }.value
            guard !helpers.isEmpty, !paused, policy.appBlock(for: identity)?.includeBackgroundProcesses == true else { return }
            for h in helpers where ProcessScanner.path(of: h.pid) == h.executablePath { kill(h.pid, SIGTERM) }
            try? await Task.sleep(for: .seconds(1))
            guard !paused, policy.appBlock(for: identity)?.includeBackgroundProcesses == true else { return }
            for h in helpers where ProcessScanner.path(of: h.pid) == h.executablePath { kill(h.pid, SIGKILL) }
        }
    }

    private func presentHUD(name: String, until: Date?) {
        guard showHUD else { return }
        let now = Date()
        if let last = lastHUD[name], now.timeIntervalSince(last) < 3 { return }
        lastHUD[name] = now
        hud.show(symbol: "hand.raised.fill", message: Self.message(name: name, until: until))
    }

    static func message(name: String, until: Date?) -> String {
        guard let until else { return "\(name) is blocked" }
        let sameDay = Calendar.current.isDate(until, inSameDayAs: Date())
        let text = sameDay ? until.formatted(date: .omitted, time: .shortened) : until.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        return "\(name) is blocked until \(text)"
    }
}
