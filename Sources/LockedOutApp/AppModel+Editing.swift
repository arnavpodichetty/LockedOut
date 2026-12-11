import AppKit
import LockedOutCore

/// Editing blocklists and settings; enforced locks; password; stats.
extension AppModel {
    // MARK: Locked state

    /// When an enforced block uses this list, the time it ends (editing is disabled until then).
    func lockedUntil(blocklist id: UUID) -> Date? {
        let fromPolicy = policy.groups.filter { $0.source.enforced && $0.blocklistID == id }.compactMap(\.source.until)
        let fromLocks = locks.filter { $0.policy.groups.contains { $0.blocklistID == id } }.map(\.until)
        return (fromPolicy + fromLocks).max()
    }

    /// When this block is running locked, the time it ends.
    func lockedUntil(session id: UUID) -> Date? {
        let fromPolicy = policy.sources.filter { $0.enforced && $0.id == id }.compactMap(\.until)
        let fromLocks = locks.filter { $0.id == id }.map(\.until)
        return (fromPolicy + fromLocks).max()
    }

    // MARK: Blocklists

    func saveBlocklist(_ list: Blocklist) {
        guard lockedUntil(blocklist: list.id) == nil else { return }
        mutate { c in
            if let i = c.blocklists.firstIndex(where: { $0.id == list.id }) { c.blocklists[i] = list } else { c.blocklists.append(list) }
        }
    }

    @discardableResult
    func addBlocklist(_ list: Blocklist = Blocklist(name: "New Blocklist")) -> UUID {
        var list = list
        var name = list.name, n = 2
        while config.blocklists.contains(where: { $0.name == name }) { name = "\(list.name) \(n)"; n += 1 }
        list.name = name
        mutate { $0.blocklists.append(list) }
        return list.id
    }

    func deleteBlocklist(_ id: UUID) {
        guard lockedUntil(blocklist: id) == nil else { return }
        mutate { c in
            c.blocklists.removeAll { $0.id == id }
            for i in c.sessions.indices { c.sessions[i].blocklistIDs.removeAll { $0 == id } }
        }
    }

    // MARK: Settings

    func updateSettings(_ change: (inout AppSettings) -> Void) {
        mutate { change(&$0.settings) }
    }

    func completeOnboarding() {
        updateSettings { $0.onboardingComplete = true }
        showOnboarding = false
    }

    // MARK: Sessions

    /// A locked block that's running; no other block can start until it ends.
    var lockedSession: FocusSession? { config.lockedSession(at: Date()) }

    /// Whether starting a block now would replace one that's running.
    var startReplacesBlock: Bool { !activeSessions.isEmpty }

    func startBlock(blocklistIDs: [UUID], minutes: Int, enforced: Bool) {
        let now = Date()
        let seconds = min(max(60, TimeInterval(minutes * 60)), FocusSession.maximumDuration)
        let names = blocklistIDs.compactMap { config.blocklist($0)?.name }
        let session = FocusSession(name: names.joined(separator: ", "), blocklistIDs: blocklistIDs, start: now,
                                   end: now.addingTimeInterval(seconds),
                                   enforced: enforced)
        mutate { $0.startSession(session, now: now) }
    }

    /// Snapshots each enforced source into a daemon-owned lock, so quitting LockedOut or editing
    /// the config can't end it early. The daemon only ever extends locks.
    func submitLocks(for policy: ActivePolicy) {
        for source in policy.sources where source.enforced && source.kind != .lock {
            guard let until = source.until, until > Date() else { continue }
            if locks.contains(where: { $0.id == source.id && $0.until >= until }) { continue }
            if let sent = submittedLocks[source.id], sent >= until { continue }
            submittedLocks[source.id] = until
            let lock = EnforcedLock(id: source.id, ownerUID: getuid(), createdAt: Date(), until: until, reason: source.name,
                                    policy: PolicyEngine.policy(forSource: source.id, in: policy))
            Task {
                do { try await store.submit(.lock(lock)) } catch { lastError = "Couldn’t lock the block: \(error.localizedDescription)" }
                try? await Task.sleep(for: .seconds(2))
                await refreshDaemon()
            }
        }
    }

    // MARK: Password

    var hasPassword: Bool { config.settings.passwordHash != nil }

    func checkPassword(_ password: String) -> Bool {
        guard let stored = config.settings.passwordHash else { return true }
        return PasswordHasher.verify(password, against: stored)
    }

    func setPassword(_ password: String?) {
        updateSettings { $0.passwordHash = password.flatMap { $0.isEmpty ? nil : PasswordHasher.hash($0) } }
        settingsUnlocked = true
    }

    /// True when settings can be changed without asking for the password.
    var settingsEditable: Bool { !hasPassword || settingsUnlocked }

    // MARK: Stats

    func countBlock() {
        guard config.settings.trackUsage else { return }
        recordStats { $0.blocks += 1 }
    }

    func recordStats(_ change: (inout UsageStats.Day) -> Void) {
        stats.update(Date(), change)
    }

    func saveUsage() {
        stats.prune(now: Date())
        let s = stats
        Task { await store.saveStats(s) }
    }

    func resetStats() {
        stats = UsageStats()
        saveUsage()
    }
}
