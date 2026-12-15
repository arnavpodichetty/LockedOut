import Foundation
import LockedOutCore

/// All of the app's disk I/O, kept off the main actor.
actor ConfigStore {
    let home = NSHomeDirectory()
    // Ignore queued writes and the quit handler after an uninstall with data removal.
    private var deleted = false
    var directory: String { LockedOutPaths.userDirectory(home: home) }

    private func ensureDirectories() {
        for dir in [directory, LockedOutPaths.requestsDirectory(home: home)] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
    }

    /// Loads config.json, creating it with the built-in presets on first run. A damaged file
    /// is set aside (never silently overwritten) and a fresh config is used.
    func load() -> LockedOutConfig {
        ensureDirectories()
        let path = LockedOutPaths.configFile(home: home)
        guard FileManager.default.fileExists(atPath: path) else {
            let initial = LockedOutConfig.initial()
            try? save(initial)
            return initial
        }
        do {
            return try JSONStore.load(LockedOutConfig.self, from: path)
        } catch {
            let aside = path + ".damaged-\(Int(Date().timeIntervalSince1970))"
            try? FileManager.default.moveItem(atPath: path, toPath: aside)
            let initial = LockedOutConfig.initial()
            try? save(initial)
            return initial
        }
    }

    func save(_ config: LockedOutConfig) throws {
        guard !deleted else { return }
        ensureDirectories()
        try JSONStore.save(config, to: LockedOutPaths.configFile(home: home), mode: 0o600)
    }

    func loadStats() -> UsageStats {
        (try? JSONStore.load(UsageStats.self, from: LockedOutPaths.statsFile(home: home))) ?? UsageStats()
    }

    func saveStats(_ stats: UsageStats) {
        guard !deleted else { return }
        ensureDirectories()
        try? JSONStore.save(stats, to: LockedOutPaths.statsFile(home: home), mode: 0o600)
    }

    private var reasonsPath: String { directory + "/reasons.json" }

    func loadReasons() throws -> [SessionReason] {
        do { return try JSONStore.load([SessionReason].self, from: reasonsPath, limit: 32 << 20) }
        catch AtomicFileError.posix(_, ENOENT) { return [] }
    }

    func appendReason(_ reason: SessionReason) throws {
        guard !deleted else { return }
        ensureDirectories()
        var entries = try loadReasons()
        entries.append(reason)
        try JSONStore.save(entries, to: reasonsPath, mode: 0o600)
    }

    func clearReasons() throws {
        do { try FileManager.default.removeItem(atPath: reasonsPath) }
        catch CocoaError.fileNoSuchFile { }
    }

    /// Drops a request for the daemon (it watches this folder).
    func submit(_ request: DaemonRequest) throws {
        guard !deleted else { return }
        ensureDirectories()
        let path = LockedOutPaths.requestsDirectory(home: home) + "/\(UUID().uuidString).json"
        try JSONStore.save(request, to: path, mode: 0o600)
    }

    /// state.json and the locks that apply to this user. Nil if the daemon isn't running.
    func loadDaemon() -> (state: DaemonState?, locks: [EnforcedLock]) {
        let state = try? JSONStore.load(DaemonState.self, from: LockedOutPaths.stateFile)
        let book = (try? JSONStore.load(LockBook.self, from: LockedOutPaths.locksFile)) ?? LockBook()
        return (state, book.active(for: getuid(), at: Date()))
    }

    func deleteUserData() throws {
        do { try FileManager.default.removeItem(atPath: directory) }
        catch CocoaError.fileNoSuchFile { }
        deleted = true
    }
}

extension DailyLimitUsage {
    private static let defaultsKey = "dailyLimitUsage"

    static func clearSaved() { UserDefaults.standard.removeObject(forKey: defaultsKey) }

    static func loadSaved() -> DailyLimitUsage {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let usage = try? JSONDecoder().decode(DailyLimitUsage.self, from: data) else { return DailyLimitUsage() }
        return usage
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }
}
