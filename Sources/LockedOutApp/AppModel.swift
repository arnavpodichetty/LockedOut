import AppKit
import Observation
import LockedOutCore
import os

private let log = Logger(subsystem: LockedOutIdentifiers.appBundleID, category: "model")

@MainActor
@Observable
final class AppModel {
    private(set) var config = LockedOutConfig()
    private(set) var policy = ActivePolicy()
    private(set) var daemonState: DaemonState?
    private(set) var daemonStatus: DaemonService.Status = .notRegistered
    private(set) var locks: [EnforcedLock] = []
    private(set) var loaded = false
    var lastError: String?
    private(set) var browserProblem: String?
    /// Whether LockedOut can change other apps' notification settings (needs Full Disk Access).
    private(set) var notificationAccess: NotificationSilencer.Status = .unknown

    @ObservationIgnored let store = ConfigStore()
    @ObservationIgnored let blocker = AppBlocker()
    @ObservationIgnored let silencer = NotificationSilencer()
    private(set) var dockProblem: String?
    @ObservationIgnored private var dockTask: Task<Void, Never>?
    @ObservationIgnored private var lastDockPolicy: ActivePolicy?
    @ObservationIgnored private var restoringDock = false
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    @ObservationIgnored private var lastNotificationUpdate: (policy: ActivePolicy, enabled: Bool)?
    @ObservationIgnored private(set) lazy var browsers: BrowserMonitor = {
        let m = BrowserMonitor(hud: blocker.hud)
        m.onProblem = { [weak self] in self?.browserProblem = $0 }
        return m
    }()
    var stats = UsageStats()
    @ObservationIgnored private var reasonWrite: Task<Void, Never>?

    func saveReason(_ reason: SessionReason) {
        let previous = reasonWrite
        reasonWrite = Task {
            await previous?.value
            do { try await store.appendReason(reason) }
            catch { lastError = "Couldn’t save your reason. \(error.localizedDescription)" }
        }
    }

    func savedReasons() async throws -> [SessionReason] {
        await reasonWrite?.value
        return try await store.loadReasons()
    }

    func clearReasons() async throws {
        await reasonWrite?.value
        try await store.clearReasons()
    }

    private(set) var userDataDeleted = false
    /// Today's time on blocklists with a daily limit. Kept in UserDefaults; see `saveLimitUsage`.
    var limitUsage = DailyLimitUsage.loadSaved()
    @ObservationIgnored var submittedLocks: [UUID: Date] = [:]
    @ObservationIgnored lazy var usage = UsageTracker(model: self)
    var showOnboarding = false
    /// Opens the Permissions window (on launch, when something LockedOut needs isn't allowed yet).
    var showPermissions = false
    /// The page shown in the main window.
    var mainPage: SettingsPage? = .home
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var transitionTask: Task<Void, Never>?
    @ObservationIgnored private var daemonPollTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var screensAsleep = false

    // MARK: Startup

    func start() {
        guard !loaded else { return }
        Task {
            config = await store.load()
            stats = await store.loadStats()
            loaded = true
            hookBlockCounters()
            usage.start()
            #if DEBUG
            // Developer aid: open LockedOut.app --args -LockedOutStartPage blocklists
            if let raw = UserDefaults.standard.string(forKey: "LockedOutStartPage"), let page = SettingsPage(rawValue: raw) {
                mainPage = page
            }
            // Developer aid: LOCKEDOUT_SHOW=onboarding,permissions,hud opens those windows at launch
            // (hud: shows the blocked-app HUD 20 times, which used to crash the app).
            let show = ProcessInfo.processInfo.environment["LOCKEDOUT_SHOW"] ?? ""
            if show.contains("onboarding") { showOnboarding = true }
            if show.contains("permissions") { showPermissions = true }
            if show.contains("hud") {
                Task {
                    for i in 0..<20 {
                        try? await Task.sleep(for: .seconds(1.5))
                        blocker.hud.show(symbol: "hand.raised.fill", message: "Test \(i + 1) of 20")
                    }
                }
            }
            #endif
            await refreshDaemon()
            refreshNotificationAccess()
            if !config.settings.onboardingComplete {
                showOnboarding = true
            } else if await needsPermissions() {
                showPermissions = true
            }
            reevaluate()
            startDaemonPolling()
            await repairDaemonIfStale()
        }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reevaluate() }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = true }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.screensAsleep = false
                self?.reevaluate()
            }
        })
        // Manual clock changes can start or end a block.
        observers.append(NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reevaluate() }
        })
    }

    private func hookBlockCounters() {
        blocker.onBlocked = { [weak self] in self?.countBlock() }
        browsers.onBlocked = { [weak self] in self?.countBlock() }
    }

    /// Hiding notifications is on, but LockedOut doesn't have Full Disk Access yet.
    var notificationsNeedAccess: Bool {
        config.settings.hideBlockedNotifications && notificationAccess == .needsAccess
    }

    /// Rechecks Full Disk Access (the user may have just turned it on), then applies the setting.
    func refreshNotificationAccess() {
        let status: NotificationSilencer.Status = NotificationSilencer.hasAccess ? .ready : .needsAccess
        let gained = notificationAccess != .ready && status == .ready
        if notificationAccess != status { notificationAccess = status }
        if gained && loaded { updateNotifications(force: true) }
    }

    // MARK: Policy

    private func updateDockPins() {
        let target = !restoringDock && config.settings.hideBlockedDockApps ? policy : ActivePolicy()
        guard target != lastDockPolicy else { return }
        lastDockPolicy = target
        let previous = dockTask
        dockTask = Task {
            await previous?.value
            do {
                try await Task.detached { try DockPreferences.update(target) }.value
                dockProblem = nil
            } catch {
                dockProblem = "Couldn’t update Dock pins. LockedOut will try again automatically."
                log.error("Dock update failed: \(String(describing: error))")
                if lastDockPolicy == target { lastDockPolicy = nil }
            }
        }
    }

    func restoreDockPins() async {
        restoringDock = true
        updateDockPins()
        await dockTask?.value
    }

    func updateNotifications(force: Bool = false) {
        let policy = self.policy, enabled = config.settings.hideBlockedNotifications
        // Reading usernoted's settings isn't free; most config edits don't change what's muted.
        if !force, let last = lastNotificationUpdate, last.policy == policy, last.enabled == enabled { return }
        lastNotificationUpdate = (policy, enabled)
        let previous = silenceTask
        silenceTask = Task { [silencer] in
            await previous?.value
            let status = await silencer.update(policy: policy, enabled: enabled)
            if self.notificationAccess != status { self.notificationAccess = status }
        }
    }

    /// Gives every app its notifications back (LockedOut is quitting), after any pending update.
    func restoreNotifications() async {
        await silenceTask?.value
        await silencer.update(policy: ActivePolicy(), enabled: false)
    }

    /// Recomputes what's blocked now and schedules exactly one wake-up for the next change.
    func reevaluate() {
        let now = Date()
        let newPolicy = PolicyEngine.evaluate(config: config, locks: locks, at: now)
        if newPolicy != policy { policy = newPolicy }
        DockIcon.update(blocking: newPolicy.isActive)
        blocker.showHUD = config.settings.showHUD
        blocker.update(policy: newPolicy)
        if loaded {
            browsers.update(policy: newPolicy, settings: config.settings, hostsActive: daemonRunning)
            submitLocks(for: newPolicy)
            updateNotifications()
            updateDockPins()
        }

        transitionTask?.cancel()
        if let next = PolicyEngine.nextTransition(config: config, locks: locks, after: now) {
            let delay = max(0.1, next.timeIntervalSince(now) + 0.05)
            transitionTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.reevaluate()
            }
        }
    }

    @discardableResult
    func mutate<T>(_ change: (inout LockedOutConfig) -> T) -> T {
        var c = config
        let result = change(&c)
        c.pruneSessions(now: Date())
        guard c != config else { return result }
        config = c
        reevaluate()
        // Coalesce bursts (typing in a field) into one write; the daemon reloads on each write.
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            do { try await store.save(c) } catch {
                lastError = "Couldn’t save settings: \(error.localizedDescription)"
            }
        }
        return result
    }

    /// Writes pending changes and today's statistics now (before quitting).
    func flushSave() async {
        guard loaded else { return }
        saveLimitUsage()
        saveTask?.cancel()
        await reasonWrite?.value
        try? await store.save(config)
        if config.settings.trackUsage { await store.saveStats(stats) }
    }

    // MARK: Sessions

    var activeSessions: [FocusSession] {
        let now = Date()
        return config.sessions.filter { $0.start <= now && now < $0.end }
    }

    func endBreak(_ id: UUID) {
        mutate { $0.endBreak(id, now: Date()) }
    }

    // MARK: Daemon

    private func startDaemonPolling() {
        daemonPollTask?.cancel()
        daemonPollTask = Task { [weak self] in
            while !Task.isCancelled {
                // Check every few seconds while waiting for approval in Login Items, so the
                // app notices the switch being turned on right away; otherwise every 30 s.
                let waiting = self?.daemonStatus == .requiresApproval
                try? await Task.sleep(for: .seconds(waiting ? 2 : 30), tolerance: .seconds(waiting ? 0.5 : 10))
                guard let self, !self.screensAsleep else { continue }
                let wasWaiting = self.daemonStatus == .requiresApproval
                await self.refreshDaemon()
                if wasWaiting, self.daemonStatus.isOn {
                    self.blocker.hud.show(symbol: "checkmark.shield.fill", message: "Background service is on", duration: 2.5)
                    await self.repairDaemonIfStale()
                }
            }
        }
    }

    func refreshDaemon() async {
        if loaded && dockProblem != nil { updateDockPins() }
        daemonStatus = DaemonService.status
        let (state, newLocks) = await store.loadDaemon()
        daemonState = state
        if daemonStatus.isOn, daemonRunning, lastError?.contains("background service") == true { lastError = nil }
        if newLocks != locks {
            locks = newLocks
            reevaluate()
        } else if loaded {
            browsers.update(policy: policy, settings: config.settings, hostsActive: daemonRunning)
        }
    }

    /// True if the daemon has published state recently.
    var daemonRunning: Bool {
        guard let s = daemonState else { return false }
        return Date().timeIntervalSince(s.updatedAt) < 150 && (kill(s.pid, 0) == 0 || errno == EPERM)
    }

    /// After LockedOut is updated in place, macOS can refuse to start the daemon registered by
    /// the previous copy (ad-hoc signatures change with every build: "Launch Constraint
    /// Violation"). If the service is on but the daemon hasn't published state, re-register once.
    private func repairDaemonIfStale() async {
        guard daemonStatus == .enabled, !daemonRunning else { return }
        try? await Task.sleep(for: .seconds(8))
        await refreshDaemon()
        guard daemonStatus == .enabled, !daemonRunning else { return }
        log.notice("Background service is enabled but not running; re-registering")
        do {
            try await DaemonService.unregister()
            try? await Task.sleep(for: .seconds(3))
            try DaemonService.register()
        } catch {
            log.error("Re-registering failed: \(error.localizedDescription, privacy: .public)")
        }
        try? await Task.sleep(for: .seconds(4))
        await refreshDaemon()
    }

    /// The background service hasn't been turned on or approved yet.
    var daemonNeedsSetup: Bool {
        daemonStatus == .notRegistered || daemonStatus == .requiresApproval
    }

    /// Running browsers whose Automation permission hasn't been asked for yet. (macOS can only
    /// ask about a browser while it's open; ones the user said no to aren't asked again.)
    func browsersNeedingPermission() async -> [BrowserInfo] {
        var out: [BrowserInfo] = []
        for b in BrowserAccess.installed {
            if await BrowserAccess.status(b) == .needsPermission { out.append(b) }
        }
        return out
    }

    func needsPermissions() async -> Bool {
        if daemonNeedsSetup { return true }
        if notificationsNeedAccess { return true }
        return await !browsersNeedingPermission().isEmpty
    }

    func enableDaemon() {
        var failure: Error?
        do { try DaemonService.register() } catch { failure = error }
        daemonStatus = DaemonService.status
        switch daemonStatus {
        case .requiresApproval:
            // register() throws "Operation not permitted" until the user approves it in
            // Login Items. That's the normal first-run path, not an error.
            lastError = nil
            DaemonService.openLoginItemsSettings()
        case .enabled, .installedByScript:
            lastError = nil
        case .notRegistered, .unavailable:
            if let failure {
                log.error("Daemon registration failed: \(failure.localizedDescription, privacy: .public)")
                lastError = "macOS didn’t accept the background service (\(failure.localizedDescription)). As a fallback, run “sudo scripts/install.sh” in Terminal."
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            await refreshDaemon()
        }
    }

    // MARK: Uninstall

    var uninstallBlockedReason: String? {
        if policy.isEnforced || !locks.isEmpty {
            let until = (locks.map(\.until) + [policy.enforcedUntil].compactMap { $0 }).max()
            return "A lockdown is running\(until.map { " until " + $0.formatted(date: .omitted, time: .shortened) } ?? ""). You can uninstall when it ends."
        }
        if daemonStatus == .installedByScript {
            return "The background service was installed with install.sh. Run “sudo ./scripts/uninstall.sh” in Terminal instead."
        }
        return nil
    }

    /// Restores everything LockedOut changed, unregisters the daemon and login item, and
    /// moves the app to the Trash. User data is kept unless `deleteData`.
    func uninstall(deleteData: Bool) async -> String? {
        if let reason = uninstallBlockedReason { return reason }

        // Don't start a new daily-limit session while waiting for cleanup.
        usage.stop()
        var completed = false
        defer {
            if !completed {
                restoringDock = false
                updateDockPins()
                usage.start()
            }
        }
        mutate { $0.sessions.removeAll() }

        await flushSave()

        await restoreDockPins()
        if dockProblem != nil { return "Couldn’t restore Dock pins. Please try again before uninstalling." }

        // 2. Ask the daemon to clean /etc/hosts and its data, then wait for it.
        if daemonRunning {
            do { try await store.submit(.prepareUninstall) } catch {
                return "Couldn’t request cleanup: \(error.localizedDescription)"
            }
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(250))
                await refreshDaemon()
                if daemonState?.uninstallPrepared == true { break }
                if let e = daemonState?.lastError, e.contains("refused") { return e }
            }
            guard daemonState?.uninstallPrepared == true else {
                return "The background service didn’t confirm cleanup. Please try again."
            }
        }

        // 3. Unregister the daemon (launchd stops it; it removes anything left on exit) and login item.
        do { try await DaemonService.unregister() } catch {
            return "Couldn’t remove the background service: \(error.localizedDescription)"
        }
        try? DaemonService.setLaunchAtLogin(false)

        // 4. Optional user data, then the app itself.
        if deleteData {
            saveTask?.cancel()
            await restoreNotifications()
            do { try await store.deleteUserData() } catch {
                return "Couldn’t delete user data: \(error.localizedDescription)"
            }
            userDataDeleted = true
            DailyLimitUsage.clearSaved()
        }
        let appURL = Bundle.main.bundleURL
        if appURL.pathExtension == "app" {
            _ = try? await NSWorkspace.shared.recycle([appURL])
        }
        completed = true
        NSApp.terminate(nil)
        return nil
    }
}
