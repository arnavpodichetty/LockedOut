import Foundation
import LockedOutCore
import SystemConfiguration

/// The enforcement backstop. All state is confined to `queue`.
final class Daemon: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.lockedout.daemon", qos: .utility)

    private var timer: DispatchSourceTimer?
    private var userDirWatcher: DirectoryWatcher?
    private var requestsWatcher: DirectoryWatcher?
    private var consoleStore: SCDynamicStore?

    private let scanner = ProcessScanner()
    private var hosts = HostsManager()
    private var book = LockBook()
    private var journal = DaemonJournal()

    private var user: ConsoleUser?
    private var config = LockedOutConfig()
    private var configSignature: String?

    private struct Pending { var firstSeen: TimeInterval; var termSent: TimeInterval?; var killSent: TimeInterval? }
    private var pending: [pid_t: Pending] = [:]

    /// Work that depends only on the policy, redone when it changes instead of every tick
    /// (the 1 s tick checks every process against every app rule).
    private var cachedPolicy = ActivePolicy()
    private var cachedDomains = Set<String>()
    private var matchCache: [AppIdentity: AppBlockMatch?] = [:]

    private var lastWall = Date()
    private var lastMono = monotonicSeconds()
    private var lastPublished: DaemonState?
    private var lastPublishedAt: TimeInterval = 0
    private var lastGUILaunch: TimeInterval = -.infinity
    private var uninstallPreparedAt: TimeInterval?
    private var lastError: String?
    /// This binary's file when the daemon started; see `exitIfReplaced()`.
    private let startedExecutable = Daemon.executableID()

    // MARK: Lifecycle

    func start() {
        queue.async { [self] in
            ensureSystemDirectory()
            book = (try? JSONStore.load(LockBook.self, from: LockedOutPaths.locksFile)) ?? LockBook()
            journal = (try? JSONStore.load(DaemonJournal.self, from: LockedOutPaths.journalFile)) ?? DaemonJournal()
            log.info("lockedoutd \(daemonVersion, privacy: .public) starting; \(self.book.locks.count) lock(s) on disk")
            watchConsoleUser()
            tick()
        }
    }

    /// SIGTERM from launchd (shutdown, logout, unregister, uninstall). Fail open: remove our
    /// /etc/hosts section. Locks stay on disk and resume if the daemon starts again.
    func shutdown() {
        queue.sync { stopEnforcing() }
    }

    /// Runs on `queue`.
    private func stopEnforcing() {
        do { try hosts.reconcile([], journal: &journal) } catch { log.error("hosts cleanup failed: \(String(describing: error), privacy: .public)") }
        clearLeftoverAppLock()
        if uninstallPreparedAt != nil {
            try? FileManager.default.removeItem(atPath: LockedOutPaths.systemDirectory)
        } else {
            saveJournal()
            publishState(policy: ActivePolicy(), now: Date(), force: true)
        }
        log.info("lockedoutd stopped")
    }

    // MARK: Main loop

    private func scheduleTick(after delay: TimeInterval, leeway: DispatchTimeInterval) {
        if timer == nil {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
        timer?.schedule(deadline: .now() + max(0.05, delay), repeating: .never, leeway: leeway)
    }

    /// Something changed (config file, request, console user): re-evaluate soon, coalescing bursts.
    private func poke() {
        scheduleTick(after: 0.15, leeway: .milliseconds(50))
    }

    private func tick() {
        exitIfReplaced()
        let now = Date()
        let mono = monotonicSeconds()
        checkClock(now: now, mono: mono)
        refreshUser()
        loadUserFiles()
        processRequests(now: now)
        if book.prune(now: now) { saveLocks() }
        if let at = uninstallPreparedAt, mono - at > 120 { uninstallPreparedAt = nil }   // app never unregistered us

        let policy = currentPolicy(now: now)
        if policy != cachedPolicy {
            cachedPolicy = policy
            cachedDomains = HostsFile.domains(for: policy)
            matchCache.removeAll()
        }
        reconcileHosts(cachedDomains)
        let procs = enforceApps(policy: policy, mono: mono)
        superviseGUI(policy: policy, procs: procs, mono: mono)
        publishState(policy: policy, now: now)

        // 1 Hz only while there are apps to police; every 5 s during a locked block (to relaunch
        // LockedOut if it's quit); otherwise sleep until the next block starts or ends, waking at
        // least every 10 s to notice console-user switches and file edits.
        let fast = !pending.isEmpty || policy.groups.contains { !$0.apps.isEmpty }
        var delay: TimeInterval = fast ? 1 : policy.isEnforced ? 5 : 10
        let locks = user.map { book.active(for: $0.uid, at: now) } ?? []
        if let next = PolicyEngine.nextTransition(config: config, locks: locks, after: now) {
            delay = min(delay, next.timeIntervalSince(now) + 0.05)
        }
        scheduleTick(after: delay, leeway: fast ? .milliseconds(250) : .seconds(2))
    }

    private func currentPolicy(now: Date) -> ActivePolicy {
        guard let user, uninstallPreparedAt == nil else { return ActivePolicy() }
        return PolicyEngine.evaluate(config: config, locks: book.active(for: user.uid, at: now), at: now)
    }

    // MARK: Clock tampering

    private func checkClock(now: Date, mono: TimeInterval) {
        let skew = book.compensateClockJump(wallDelta: now.timeIntervalSince(lastWall), monotonicDelta: mono - lastMono)
        if skew > 0 {
            log.notice("Clock moved ahead by \(Int(skew))s; extended locks to match")
            saveLocks()
        }
        lastWall = now
        lastMono = mono
    }

    // MARK: Console user and their files

    private func watchConsoleUser() {
        var ctx = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<Daemon>.fromOpaque(info).takeUnretainedValue().poke()
        }
        guard let store = SCDynamicStoreCreate(nil, "lockedoutd" as CFString, callback, &ctx) else { return }
        let key = SCDynamicStoreKeyCreateConsoleUser(nil)
        SCDynamicStoreSetNotificationKeys(store, [key] as CFArray, nil)
        SCDynamicStoreSetDispatchQueue(store, queue)
        consoleStore = store
    }

    private func refreshUser() {
        let current = ConsoleUser.current()
        guard current != user else { return }
        user = current
        log.info("Console user: \(current?.name ?? "none", privacy: .public)")
        config = LockedOutConfig(); configSignature = nil
        pending.removeAll()
        userDirWatcher = nil
        requestsWatcher = nil
    }

    private func loadUserFiles() {
        guard let user else { return }
        let dir = LockedOutPaths.userDirectory(home: user.home)
        if userDirWatcher == nil {
            userDirWatcher = DirectoryWatcher(path: dir, queue: queue) { [weak self] in self?.poke() }
        }
        if requestsWatcher == nil {
            requestsWatcher = DirectoryWatcher(path: LockedOutPaths.requestsDirectory(home: user.home), queue: queue) { [weak self] in self?.poke() }
        }

        let configPath = LockedOutPaths.configFile(home: user.home)
        let sig = AtomicFile.signature(configPath)
        if sig != configSignature {
            configSignature = sig
            if sig == nil {
                config = LockedOutConfig()
            } else if isOwned(configPath, by: user.uid), let loaded = try? JSONStore.load(LockedOutConfig.self, from: configPath) {
                config = loaded
            } else {
                log.error("Couldn't read config.json; keeping the last good copy")
            }
        }
    }

    private func isOwned(_ path: String, by uid: uid_t) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_uid == uid && (st.st_mode & S_IFMT) == S_IFREG
    }

    // MARK: Requests from the app

    private func processRequests(now: Date) {
        guard let user else { return }
        let dir = LockedOutPaths.requestsDirectory(home: user.home)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let path = dir + "/" + name
            defer { unlink(path) }
            guard isOwned(path, by: user.uid), let request = try? JSONStore.load(DaemonRequest.self, from: path, limit: 2 << 20) else {
                log.error("Ignored malformed request \(name, privacy: .public)")
                continue
            }
            switch request {
            case .lock(var lock):
                lock.ownerUID = user.uid
                do {
                    try book.add(lock, now: now)
                    lastError = nil
                    saveLocks()
                    log.notice("Locked “\(lock.reason, privacy: .public)” until \(lock.until, privacy: .public)")
                } catch {
                    lastError = error.description
                    log.error("Lock refused: \(error.description, privacy: .public)")
                }
            case .prepareUninstall:
                if book.locks.contains(where: { $0.isActive(at: now) }) {
                    lastError = "Uninstall refused: a lock is active."
                    log.notice("Uninstall refused while locked")
                } else {
                    do { try hosts.reconcile([], journal: &journal) } catch {
                        lastError = "Uninstall refused: couldn’t clean up /etc/hosts: \(error)"
                        hosts.invalidate()
                        continue
                    }
                    uninstallPreparedAt = monotonicSeconds()
                    clearLeftoverAppLock()
                    try? FileManager.default.removeItem(atPath: LockedOutPaths.locksFile)
                    try? FileManager.default.removeItem(atPath: LockedOutPaths.hostsBackupFile)
                    try? FileManager.default.removeItem(atPath: LockedOutPaths.journalFile)
                    log.notice("Prepared for uninstall")
                }
            }
        }
    }

    // MARK: /etc/hosts

    private func reconcileHosts(_ domains: Set<String>) {
        do {
            let changed = try hosts.reconcile(domains, journal: &journal)
            if changed { saveJournal() }
        } catch {
            lastError = "Couldn’t update /etc/hosts: \(error)"
            hosts.invalidate()
        }
    }

    // MARK: Leftover Trash lock

    /// Older versions could flag LockedOut.app "Locked" (UF_IMMUTABLE) during a lock. Clears
    /// that flag if the journal says we set it; only ever touches our own bundle.
    private func clearLeftoverAppLock() {
        guard let path = journal.appLockedPath else { return }
        var st = stat()
        guard lstat(path, &st) == 0 else { journal.appLockedPath = nil; saveJournal(); return }
        let flagged = st.st_flags & UInt32(UF_IMMUTABLE) != 0
        if !flagged || chflags(path, st.st_flags & ~UInt32(UF_IMMUTABLE)) == 0 {
            journal.appLockedPath = nil
            saveJournal()
            log.notice("Unlocked LockedOut.app")
        }
    }

    // MARK: App enforcement

    /// Closes or kills blocked apps that the app (the primary, event-driven layer) didn't stop.
    private func enforceApps(policy: ActivePolicy, mono: TimeInterval) -> [ProcessInfoRecord] {
        guard let user else { pending.removeAll(); return [] }
        let hasAppRules = policy.groups.contains { !$0.apps.isEmpty }
        guard hasAppRules || policy.isEnforced else { pending.removeAll(); return [] }

        let procs = scanner.scan(uid: user.uid)
        guard hasAppRules else { pending.removeAll(); return procs }
        let guiAlive = procs.contains { $0.bundleID == LockedOutIdentifiers.appBundleID && $0.isMainExecutable }
        let myPID = getpid()
        var live = Set<pid_t>()

        for p in procs where p.pid != myPID {
            guard let match = appBlock(for: p.identity, in: policy) else { continue }
            if !p.isMainExecutable && !match.includeBackgroundProcesses { continue }
            live.insert(p.pid)
            var state = pending[p.pid] ?? Pending(firstSeen: mono)

            // While the app is running it closes apps gracefully within a second; give it time.
            let grace: TimeInterval = guiAlive ? (match.method == .close ? 4 : 2) : 0
            let killAfter: TimeInterval = match.method == .close ? 3 : 1
            if state.termSent == nil, mono - state.firstSeen >= grace {
                kill(p.pid, SIGTERM)
                state.termSent = mono
                log.notice("Sent SIGTERM to \(p.appName, privacy: .public) (\(p.pid))")
            } else if let term = state.termSent, state.killSent == nil, mono - term >= killAfter {
                kill(p.pid, SIGKILL)
                state.killSent = mono
                log.notice("Sent SIGKILL to \(p.appName, privacy: .public) (\(p.pid))")
            }
            pending[p.pid] = state
        }
        pending = pending.filter { live.contains($0.key) }
        return procs
    }

    /// `policy.appBlock(for:)`, remembered per app until the policy changes.
    private func appBlock(for identity: AppIdentity, in policy: ActivePolicy) -> AppBlockMatch? {
        if let hit = matchCache[identity] { return hit }
        let match = policy.appBlock(for: identity)
        if matchCache.count > 5000 { matchCache.removeAll() }
        matchCache[identity] = .some(match)
        return match
    }

    // MARK: Keeping the app alive during locks

    private func superviseGUI(policy: ActivePolicy, procs: [ProcessInfoRecord], mono: TimeInterval) {
        guard let user else { return }
        let guiAlive = procs.contains { $0.bundleID == LockedOutIdentifiers.appBundleID && $0.isMainExecutable }
        if policy.isEnforced, !guiAlive, mono - lastGUILaunch > 15, let appPath = ownAppPath() {
            lastGUILaunch = mono
            log.notice("Relaunching LockedOut during an enforced block")
            Shell.runAsUser(user, ["/usr/bin/open", "-g", "-a", appPath], label: "relaunch app")
        }
    }

    private func ownAppPath() -> String? {
        guard let exe = Bundle.main.executablePath else { return nil }
        return AppBundlePath.outermostApp(forExecutable: exe)
    }

    // MARK: Updates

    private static func executableID() -> (dev: dev_t, ino: ino_t)? {
        var st = stat()
        guard let exe = Bundle.main.executablePath, stat(exe, &st) == 0 else { return nil }
        return (st.st_dev, st.st_ino)
    }

    /// An update (Sparkle) swaps in a new LockedOut.app while this process keeps running the old
    /// binary. Exit when the file at our path is a different one; launchd (KeepAlive) starts the
    /// new daemon within seconds, and it reloads the locks from disk.
    private func exitIfReplaced() {
        guard let old = startedExecutable, let now = Self.executableID(), now != old else { return }
        log.notice("lockedoutd was updated on disk; restarting to run the new version")
        stopEnforcing()
        exit(0)
    }

    // MARK: Persistence

    private func saveLocks() {
        do { try JSONStore.save(book, to: LockedOutPaths.locksFile, mode: 0o644, owner: 0, group: 0) }
        catch { lastError = "Couldn’t save locks: \(error)" }
    }

    private func saveJournal() {
        try? JSONStore.save(journal, to: LockedOutPaths.journalFile, mode: 0o600, owner: 0, group: 0)
    }

    private func publishState(policy: ActivePolicy, now: Date, force: Bool = false) {
        guard uninstallPreparedAt == nil || force else {
            writeState(DaemonState(version: daemonVersion, pid: getpid(), updatedAt: now, consoleUID: user?.uid, locks: [],
                                   activeSourceNames: [], hostsDomainCount: 0, lastError: nil, uninstallPrepared: true), now: now)
            return
        }
        let state = DaemonState(
            version: daemonVersion, pid: getpid(), updatedAt: now, consoleUID: user?.uid,
            locks: book.locks.map { .init(id: $0.id, reason: $0.reason, until: $0.until, ownerUID: $0.ownerUID) },
            activeSourceNames: policy.sources.map(\.name), hostsDomainCount: hosts.currentCount, lastError: lastError)
        var comparable = state; comparable.updatedAt = .distantPast
        let mono = monotonicSeconds()
        if !force, comparable == lastPublished, mono - lastPublishedAt < 60 { return }
        lastPublished = comparable
        lastPublishedAt = mono
        writeState(state, now: now)
    }

    private func writeState(_ state: DaemonState, now: Date) {
        ensureSystemDirectory()
        try? JSONStore.save(state, to: LockedOutPaths.stateFile, mode: 0o644, owner: 0, group: 0)
    }
}
