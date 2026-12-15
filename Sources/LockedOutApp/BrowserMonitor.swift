import AppKit
import LockedOutCore
import os

private let log = Logger(subsystem: LockedOutIdentifiers.appBundleID, category: "browser")

/// Runs AppleScript off the main thread, one serial queue per browser, so a browser that is
/// slow (or waiting on a permission prompt) never holds up the others. Before sending anything
/// it checks the Automation permission without waiting; if macOS still needs to ask, it asks
/// on a separate thread and skips that browser until the user answers.
final class ScriptRunner: @unchecked Sendable {
    enum Failure: Error, Equatable {
        case notPermitted      // the user said no in Privacy & Security › Automation
        case awaitingConsent   // macOS is asking the user right now
        case notRunning
        case timedOut
        case unsupported       // the browser doesn't understand the script
        case other(Int)
    }

    private let lock = NSLock()
    private var queues: [String: DispatchQueue] = [:]
    private var cache: [String: NSAppleScript] = [:]
    private var granted: Set<String> = []
    private var asking: Set<String> = []
    private let consentQueue = DispatchQueue(label: "com.lockedout.applescript.consent", qos: .utility)

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private func queue(for bundleID: String) -> DispatchQueue {
        locked {
            if let q = queues[bundleID] { return q }
            let q = DispatchQueue(label: "com.lockedout.applescript.\(bundleID)", qos: .utility)
            queues[bundleID] = q
            return q
        }
    }

    /// Checks (and if needed, requests) permission. Called on the browser's queue.
    private func checkPermission(_ bundleID: String) -> Failure? {
        if locked({ granted.contains(bundleID) }) { return nil }
        let status = BrowserAccess.permission(bundleID, ask: false)
        switch Int(status) {
        case Int(noErr):
            locked { _ = granted.insert(bundleID) }
            return nil
        case -1744:   // errAEEventWouldRequireUserConsent
            let start = locked { asking.insert(bundleID).inserted }
            if start {
                consentQueue.async { [self] in
                    let answer = BrowserAccess.permission(bundleID, ask: true)   // waits for the user
                    locked {
                        asking.remove(bundleID)
                        if answer == noErr { granted.insert(bundleID) }
                    }
                }
            }
            return .awaitingConsent
        case -1743: return .notPermitted
        case -600: return .notRunning
        default: return nil   // unknown: let the script itself report
        }
    }

    /// Forgets cached permissions (after the user may have changed them).
    func resetPermissions() { locked { granted.removeAll() } }

    func run<T: Sendable>(_ bundleID: String, _ source: String, cacheKey: String? = nil,
                          parse: @escaping @Sendable (NSAppleEventDescriptor) -> T) async -> Result<T, Failure> {
        await withCheckedContinuation { cont in
            queue(for: bundleID).async { [self] in
                if let failure = checkPermission(bundleID) { cont.resume(returning: .failure(failure)); return }
                let script: NSAppleScript? = locked {
                    if let cacheKey, let cached = cache[cacheKey] { return cached }
                    let s = NSAppleScript(source: source)
                    if let cacheKey, let s { cache[cacheKey] = s }
                    return s
                }
                guard let script else { cont.resume(returning: .failure(.other(-1))); return }
                var error: NSDictionary?
                let result = script.executeAndReturnError(&error)
                if let error {
                    let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
                    let failure: Failure = switch code {
                    case -1743: .notPermitted
                    case -1744: .awaitingConsent
                    case -600, -609, -903: .notRunning
                    case -1712: .timedOut
                    case -1708, -2741, -2753, -10000: .unsupported
                    default: .other(code)
                    }
                    if failure == .notPermitted { locked { _ = granted.remove(bundleID) } }
                    cont.resume(returning: .failure(failure))
                } else {
                    cont.resume(returning: .success(parse(result)))
                }
            }
        }
    }
}

/// Reads descriptors returned by `BrowserScripts`.
enum Descriptor {
    static func string(_ d: NSAppleEventDescriptor?) -> String {
        guard let d, d.descriptorType != typeNull, d.descriptorType != 0x6D73_6E67 /* 'msng' */ else { return "" }
        return d.stringValue ?? ""
    }

    static func list(_ d: NSAppleEventDescriptor?) -> [NSAppleEventDescriptor] {
        guard let d, d.descriptorType == typeAEList else { return [] }
        return (0..<d.numberOfItems).compactMap { d.atIndex($0 + 1) }
    }

    /// `{url, title}` → (url, title), or nil for `{}`.
    static func pair(_ d: NSAppleEventDescriptor) -> (url: String, title: String)? {
        let items = list(d)
        guard items.count == 2 else { return nil }
        return (string(items[0]), string(items[1]))
    }

    struct Tab: Sendable { var window: Int; var tab: Int; var url: String; var title: String }

    /// `{{urls per window}, {titles per window}}` → flat list of tabs with 1-based indexes.
    static func tabs(_ d: NSAppleEventDescriptor) -> [Tab] {
        let parts = list(d)
        guard parts.count == 2 else { return [] }
        let urls = list(parts[0]).map { list($0).map(string) }
        let titles = list(parts[1]).map { list($0).map(string) }
        var out: [Tab] = []
        for (w, windowURLs) in urls.enumerated() {
            for (t, url) in windowURLs.enumerated() {
                let title = w < titles.count && t < titles[w].count ? titles[w][t] : ""
                out.append(Tab(window: w + 1, tab: t + 1, url: url, title: title))
            }
        }
        return out
    }
}

/// Watches the tabs of running browsers while a block has website rules or keywords, and
/// sends blocked tabs to LockedOut's block page. Talks only to browsers that are already
/// running, off the main thread, with timeouts. Polls only while something is blocked.
@MainActor
final class BrowserMonitor {
    private let runner = ScriptRunner()
    private let hud: HUDController
    private var matcher = WebPolicyMatcher(groups: [])
    private var policy = ActivePolicy()
    private var settings = AppSettings()
    /// The daemon is running, so whole-site rules are already enforced by /etc/hosts in every browser.
    private var hostsActive = false
    /// Some rule can only be enforced by reading pages (paths, keywords, exceptions…).
    private var needsPages = false
    private var loop: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var paused = false
    private var busy = false

    /// Browsers that refused Automation, or don't understand the scripts.
    private var refused: [String: ScriptRunner.Failure] = [:]
    private struct TabAction: Hashable {
        let browser: String
        let target: BrowserScripts.Target
        let url: String
    }
    private var lastAction: [TabAction: Date] = [:]
    private var lastFallbackScan: [String: Date] = [:]
    private var countdowns: [pid_t: Task<Void, Never>] = [:]
    private var lastWarned: [String: Date] = [:]

    /// Shown in the menu: which browsers need Automation permission.
    var onProblem: ((String?) -> Void)?
    var onBlocked: (() -> Void)?
    private var lastFront: (bundleID: String, url: String, title: String, at: Date)?

    init(hud: HUDController) {
        self.hud = hud
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    guard let self, let app else { return }
                    if name == NSWorkspace.didLaunchApplicationNotification { self.askOnFirstLaunch(app) }
                    guard self.isWatching else { return }
                    self.appeared(app)
                }
            })
        }
        observers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                if let pid { self?.countdowns.removeValue(forKey: pid)?.cancel() }
            }
        })
        for (name, value) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
                              (NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.paused = value
                    if !value { self?.scanAll() }
                }
            })
        }
    }

    private var isWatching: Bool { !matcher.isEmpty && !paused }

    /// Browsers asked for Automation permission at launch since LockedOut started.
    private var askedAtLaunch: Set<String> = []

    /// The first time a browser is opened, asks macOS for permission right away (once), so
    /// page and keyword blocking is ready before a block needs it. During a block the watcher
    /// asks on its own. Waits until onboarding, which asks for every browser itself.
    private func askOnFirstLaunch(_ app: NSRunningApplication) {
        guard settings.onboardingComplete, !isWatching, let b = BrowserCatalog.info(bundleID: app.bundleIdentifier),
              askedAtLaunch.insert(b.bundleID).inserted else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))   // a just-launched browser can't answer yet
            var s = await BrowserAccess.status(b)
            if s == .needsPermission { s = await BrowserAccess.requestPermission(b) }
            BrowserAccess.remember(s, for: b.bundleID)
        }
    }

    func update(policy newPolicy: ActivePolicy, settings newSettings: AppSettings, hostsActive newHostsActive: Bool) {
        settings = newSettings
        let hostsChanged = newHostsActive != hostsActive
        hostsActive = newHostsActive
        guard newPolicy != policy || hostsChanged else { return }
        policy = newPolicy
        matcher = WebPolicyMatcher(policy: newPolicy)
        needsPages = WebEnforcement.needsPageInspection(newPolicy)
        refused.removeAll()
        lastAction.removeAll()
        onProblem?(nil)
        for t in countdowns.values { t.cancel() }
        countdowns.removeAll()
        if matcher.isEmpty {
            loop?.cancel(); loop = nil
            return
        }
        scanAll()
        if loop == nil { startLoop() }
    }

    // MARK: Polling

    private func startLoop() {
        loop = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(300))
                guard let self, !Task.isCancelled else { return }
                guard self.isWatching else { continue }
                tick += 1
                // When /etc/hosts already blocks every rule, the browser only needs a check now
                // and then (for tabs that were open before the block started), not every second.
                let everySecond = self.needsPages || !self.hostsActive
                if tick % 15 == 0 {
                    self.scanAll()
                } else if everySecond || tick % 5 == 0, let front = NSWorkspace.shared.frontmostApplication,
                          let b = BrowserCatalog.info(bundleID: front.bundleIdentifier), self.readable(b) {
                    await self.checkFront(b)
                }
                if tick % 60 == 0 { self.refused.removeAll(); self.runner.resetPermissions() }   // retry after the user changes permissions
            }
        }
    }

    private func readable(_ b: BrowserInfo) -> Bool { refused[b.bundleID] == nil }

    /// A browser launched or came to the front.
    private func appeared(_ app: NSRunningApplication) {
        guard let b = BrowserCatalog.info(bundleID: app.bundleIdentifier) else { return }
        if readable(b) {
            Task { await scan(b) }
        } else {
            handleUnreadable(app, b)
        }
    }

    /// Checks every tab of every running browser.
    func scanAll() {
        guard isWatching, !busy else { return }
        let running = NSWorkspace.shared.runningApplications.compactMap { app in
            BrowserCatalog.info(bundleID: app.bundleIdentifier).map { (app, $0) }
        }
        busy = true
        Task {
            for (app, b) in running {
                if readable(b) { await scan(b) } else { handleUnreadable(app, b) }
            }
            busy = false
        }
    }

    private func checkFront(_ b: BrowserInfo) async {
        guard let source = BrowserScripts.frontTab(b) else { return }
        let result = await runner.run(b.bundleID, source, cacheKey: "front:" + b.bundleID) { Descriptor.pair($0) }
        switch result {
        case .success(let pair?):
            lastFront = (b.bundleID, pair.url, pair.title, Date())
            await evaluate(b, url: pair.url, title: pair.title, target: .front)
        case .success(nil): break
        case .failure(.other):
            // The front window has no ordinary tab (a popup, Little Arc…): check every tab instead.
            if Date().timeIntervalSince(lastFallbackScan[b.bundleID] ?? .distantPast) >= 3 {
                lastFallbackScan[b.bundleID] = Date()
                await scan(b)
            }
        case .failure(let f): failed(b, f)
        }
    }

    private func scan(_ b: BrowserInfo) async {
        guard isWatching, let source = BrowserScripts.allTabs(b) else { return }
        let result = await runner.run(b.bundleID, source, cacheKey: "all:" + b.bundleID) { Descriptor.tabs($0) }
        switch result {
        case .success(let tabs):
            log.debug("\(b.name, privacy: .public): \(tabs.count) tab(s)")
            for t in tabs { await evaluate(b, url: t.url, title: t.title, target: .tab(window: t.window, tab: t.tab)) }
        case .failure(let f): failed(b, f)
        }
    }

    private func evaluate(_ b: BrowserInfo, url: String, title: String, target: BrowserScripts.Target) async {
        guard isWatching, !url.isEmpty, case .blocked(let reason) = matcher.evaluate(url: url, title: title) else { return }
        let key = TabAction(browser: b.bundleID, target: target, url: url)
        if let last = lastAction[key], Date().timeIntervalSince(last) < 3 { return }
        if lastAction.count > 500 { lastAction.removeAll() }
        lastAction[key] = Date()

        let destination = Self.blockPageURL(for: url, reason: reason)
        guard let source = BrowserScripts.redirect(b, target: target, expectedURL: url, destination: destination) else { return }
        let result = await runner.run(b.bundleID, source) { d in Descriptor.list(d).first?.booleanValue ?? false }
        switch result {
        case .success(true):
            log.notice("Blocked \(Self.display(url), privacy: .public) in \(b.name, privacy: .public)")
            onBlocked?()
            if settings.showHUD, case .front = target {
                hud.show(symbol: "hand.raised.fill", message: AppBlocker.message(name: Self.display(url), until: reason.until))
            }
        case .success(false): break   // the tab moved on before we got there
        case .failure(let f): failed(b, f)
        }
    }

    private func failed(_ b: BrowserInfo, _ f: ScriptRunner.Failure) {
        switch f {
        case .notRunning, .timedOut, .other, .awaitingConsent:   // transient: try again next time
            log.info("\(b.name, privacy: .public) script failed: \(String(describing: f), privacy: .public)")
            return
        case .notPermitted, .unsupported:
            guard refused[b.bundleID] == nil else { return }
            refused[b.bundleID] = f
            log.error("\(b.name, privacy: .public) can't be monitored: \(String(describing: f), privacy: .public)")
            if f == .notPermitted {
                onProblem?("LockedOut needs permission to check \(b.name). Turn it on in System Settings › Privacy & Security › Automation › LockedOut.")
            }
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: b.bundleID).first {
                handleUnreadable(app, b)
            }
        }
    }

    /// The URL in the front tab of `b`, for usage stats. Reuses the last check if recent.
    func frontPage(_ b: BrowserInfo) async -> (url: String, title: String)? {
        if let f = lastFront, f.bundleID == b.bundleID, Date().timeIntervalSince(f.at) < 3 { return (f.url, f.title) }
        guard refused[b.bundleID] == nil, let source = BrowserScripts.frontTab(b) else { return nil }
        let result = await runner.run(b.bundleID, source, cacheKey: "front:" + b.bundleID) { Descriptor.pair($0) }
        guard case .success(let page?) = result else { return nil }
        lastFront = (b.bundleID, page.url, page.title, Date())
        return page
    }

    // MARK: Browsers LockedOut can't see into

    /// A browser that refused Automation can't be checked, so LockedOut can't tell which pages
    /// are open. Warn, then quit after 10 seconds. Only while websites are being blocked.
    private func handleUnreadable(_ app: NSRunningApplication, _ b: BrowserInfo) {
        guard isWatching, !app.isTerminated, countdowns[app.processIdentifier] == nil else { return }
        // Whole-site blocks already work in every browser through /etc/hosts.
        guard needsPages || !hostsActive else { return }
        let why = refused[b.bundleID] == .notPermitted ? "LockedOut isn’t allowed to check \(b.name)"
            : "LockedOut can’t check pages in \(b.name)"

        // A supported browser that didn't understand a script is LockedOut's problem, not the
        // user's: warn only. Quitting is for a refused permission.
        if refused[b.bundleID] == .unsupported {
            if let last = lastWarned[b.bundleID], Date().timeIntervalSince(last) < 300 { return }
            lastWarned[b.bundleID] = Date()
            hud.show(symbol: "exclamationmark.triangle.fill", message: why, duration: 4)
        } else {
            hud.show(symbol: "exclamationmark.triangle.fill", message: "\(why). It will quit in 10 seconds.", duration: 4)
            log.notice("\(b.name, privacy: .public) is unreadable during a block; quitting in 10 s")
            let pid = app.processIdentifier
            countdowns[pid] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(7))
                guard let self, !Task.isCancelled else { return }
                // A cancelled task may already have a replacement for this PID.
                defer { if !Task.isCancelled { self.countdowns[pid] = nil } }
                guard self.isWatching, !app.isTerminated else { return }
                self.hud.show(symbol: "exclamationmark.triangle.fill", message: "Quitting \(b.name)…", duration: 2.5)
                try? await Task.sleep(for: .seconds(3))
                guard await BrowserAccess.status(b) == .denied, !Task.isCancelled,
                      self.isWatching, !app.isTerminated else { return }
                app.terminate()
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, self.isWatching, !app.isTerminated,
                      await BrowserAccess.status(b) == .denied, !Task.isCancelled, self.isWatching else { return }
                app.forceTerminate()
            }
        }
    }

    // MARK: Block page

    static func display(_ url: String) -> String {
        guard let n = NormalizedURL(url) else { return url }
        let s = n.hostAndPath
        return s.count > 60 ? String(s.prefix(57)) + "…" : s
    }

    static func blockPageURL(for url: String, reason: WebBlockReason) -> String {
        guard let page = Bundle.main.url(forResource: "blocked", withExtension: "html", subdirectory: "Web"),
              var comps = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return "about:blank" }
        var items = [URLQueryItem(name: "u", value: String(url.prefix(2000))),
                     URLQueryItem(name: "why", value: reason.summary),
                     URLQueryItem(name: "list", value: reason.blocklistName),
                     URLQueryItem(name: "src", value: reason.sourceName)]
        if let until = reason.until { items.append(URLQueryItem(name: "until", value: String(Int(until.timeIntervalSince1970)))) }
        comps.queryItems = items
        return comps.url?.absoluteString ?? "about:blank"
    }
}
