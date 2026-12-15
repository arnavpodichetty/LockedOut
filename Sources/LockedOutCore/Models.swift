import Foundation

public enum BlockMethod: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Ask the app to quit (like ⌘Q). If it hasn't quit after a few seconds, it is force-quit.
    case close
    /// Terminate the process immediately (SIGTERM, then SIGKILL after 1 second).
    case kill
    public var id: String { rawValue }
    public var label: String { self == .close ? "Close" : "Force Quit" }
}

public struct Blocklist: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// SF Symbol name.
    public var symbol: String
    public var websites: [WebRule]
    /// Allow-exceptions: these beat any block in this list.
    public var exceptions: [WebRule]
    public var apps: [AppRule]
    public var keywords: [String]
    public var method: BlockMethod
    /// Also terminate the app's own helper and background processes.
    public var includeBackgroundProcesses: Bool
    /// Gets a tile on the Home page. Hidden lists are still under More. Display only; blocking ignores it.
    public var showOnHome: Bool
    /// Minutes a day the list's apps and sites can be used before the list is blocked until
    /// midnight. Nil = no limit.
    public var dailyLimitMinutes: Int?

    /// The limits offered in the editor, in minutes.
    public static let dailyLimitChoices = [5, 10, 15, 30, 45, 60, 90, 120, 180, 240]

    public init(id: UUID = UUID(), name: String, symbol: String = "nosign", websites: [WebRule] = [],
                exceptions: [WebRule] = [], apps: [AppRule] = [], keywords: [String] = [],
                method: BlockMethod = .close, includeBackgroundProcesses: Bool = false, showOnHome: Bool = true,
                dailyLimitMinutes: Int? = nil) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.websites = websites
        self.exceptions = exceptions
        self.apps = apps
        self.keywords = keywords
        self.method = method
        self.includeBackgroundProcesses = includeBackgroundProcesses
        self.showOnHome = showOnHome
        self.dailyLimitMinutes = dailyLimitMinutes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled"
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "nosign"
        websites = try c.decodeIfPresent([WebRule].self, forKey: .websites) ?? []
        exceptions = try c.decodeIfPresent([WebRule].self, forKey: .exceptions) ?? []
        apps = try c.decodeIfPresent([AppRule].self, forKey: .apps) ?? []
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        method = try c.decodeIfPresent(BlockMethod.self, forKey: .method) ?? .close
        includeBackgroundProcesses = try c.decodeIfPresent(Bool.self, forKey: .includeBackgroundProcesses) ?? false
        showOnHome = try c.decodeIfPresent(Bool.self, forKey: .showOnHome) ?? true
        dailyLimitMinutes = try c.decodeIfPresent(Int.self, forKey: .dailyLimitMinutes).flatMap { $0 > 0 ? min($0, 24 * 60) : nil }
    }

    public var isEmpty: Bool { websites.isEmpty && apps.isEmpty && keywords.isEmpty }
}

/// A timed block: started by hand, or started by a blocklist's daily limit running out.
public struct FocusSession: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var blocklistIDs: [UUID]
    public var start: Date
    public var end: Date
    public var enforced: Bool
    /// A break: nothing in this block is blocked from `breakStart` until `breakEnd`.
    public var breakStart: Date?
    public var breakEnd: Date?
    /// Started because a daily limit ran out. Runs until midnight and can't be ended or replaced.
    public var isDailyLimit: Bool

    /// The longest block that can be started by hand.
    public static let maximumDuration: TimeInterval = 14 * 24 * 3600

    public init(id: UUID = UUID(), name: String, blocklistIDs: [UUID], start: Date, end: Date,
                enforced: Bool = false, isDailyLimit: Bool = false) {
        self.id = id
        self.name = name
        self.blocklistIDs = blocklistIDs
        self.start = start
        self.end = end
        self.enforced = enforced
        self.breakStart = nil
        self.breakEnd = nil
        self.isDailyLimit = isDailyLimit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Block"
        blocklistIDs = try c.decodeIfPresent([UUID].self, forKey: .blocklistIDs) ?? []
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decode(Date.self, forKey: .end)
        enforced = try c.decodeIfPresent(Bool.self, forKey: .enforced) ?? false
        breakStart = try c.decodeIfPresent(Date.self, forKey: .breakStart)
        breakEnd = try c.decodeIfPresent(Date.self, forKey: .breakEnd)
        isDailyLimit = try c.decodeIfPresent(Bool.self, forKey: .isDailyLimit) ?? false
    }

    /// Between its start and end, on a break or not.
    public func isRunning(at date: Date) -> Bool { start <= date && date < end }
    public func isOnBreak(at date: Date) -> Bool {
        guard let s = breakStart, let e = breakEnd else { return false }
        return s <= date && date < e
    }
    /// Running and not on a break: what it blocks is blocked.
    public func isBlocking(at date: Date) -> Bool { isRunning(at: date) && !isOnBreak(at: date) }
    /// Can take breaks and be ended early: not locked and not a daily limit.
    public var canEnd: Bool { !enforced && !isDailyLimit }
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var showHUD = true
    /// Turn off notifications and Dock badges for blocked apps while they're blocked.
    public var hideBlockedNotifications = true
    public var hideBlockedDockApps = false
    public var trackUsage = true
    public var intentionalAccess = false
    public var saveReasons = false

    /// Reason text is never stored in the config.
    public func acceptsReason(_ reason: String) -> Bool {
        !intentionalAccess || !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// Salted hash of the optional settings password. Nil = no password.
    public var passwordHash: String?
    public var onboardingComplete = false
    /// After a break ends, how long until the next one can start, in minutes. One of `breakIntervalChoices`.
    public var breakIntervalMinutes = 30

    public static let breakIntervalChoices = [30, 45, 60]
    /// How long a break can be, in minutes.
    public static let breakLengthChoices = [1, 5, 10]
    public var breakInterval: TimeInterval {
        TimeInterval(Self.breakIntervalChoices.contains(breakIntervalMinutes) ? breakIntervalMinutes : 30) * 60
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        showHUD = try c.decodeIfPresent(Bool.self, forKey: .showHUD) ?? d.showHUD
        hideBlockedNotifications = try c.decodeIfPresent(Bool.self, forKey: .hideBlockedNotifications) ?? d.hideBlockedNotifications
        hideBlockedDockApps = try c.decodeIfPresent(Bool.self, forKey: .hideBlockedDockApps) ?? d.hideBlockedDockApps
        saveReasons = try c.decodeIfPresent(Bool.self, forKey: .saveReasons) ?? d.saveReasons
        intentionalAccess = try c.decodeIfPresent(Bool.self, forKey: .intentionalAccess) ?? d.intentionalAccess
        trackUsage = try c.decodeIfPresent(Bool.self, forKey: .trackUsage) ?? d.trackUsage
        passwordHash = try c.decodeIfPresent(String.self, forKey: .passwordHash)
        onboardingComplete = try c.decodeIfPresent(Bool.self, forKey: .onboardingComplete) ?? d.onboardingComplete
        breakIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .breakIntervalMinutes) ?? d.breakIntervalMinutes
    }
}

/// Everything the user configures. Stored in ~/Library/Application Support/LockedOut/config.json.
public struct LockedOutConfig: Codable, Hashable, Sendable {
    /// 2: adds the Gaming list. 3: adds Social Media and Shopping, and their items (and Gaming's) to Everything.
    public static let currentVersion = 3
    /// Fixed so the app and the background service, which both load the config, add the same lists.
    static let migratedGamingID = UUID(uuidString: "6A7F1C2E-3B4D-4E5F-8A9B-0C1D2E3F4A5B")!
    static let migratedSocialMediaID = UUID(uuidString: "7B8A2D3F-4C5E-4F60-9BAC-1D2E3F4A5B6C")!
    static let migratedShoppingID = UUID(uuidString: "8C9B3E4A-5D6F-4071-ACBD-2E3F4A5B6C7D")!

    public var version: Int
    public var blocklists: [Blocklist]
    public var sessions: [FocusSession]
    public var settings: AppSettings
    /// When the last break ended (or will end). The next break can start `breakInterval` after
    /// this. Kept here, not on the block, so restarting a block doesn't make a break available.
    public var lastBreakEnd: Date?

    public init(blocklists: [Blocklist] = [], sessions: [FocusSession] = [], settings: AppSettings = AppSettings()) {
        self.version = Self.currentVersion
        self.blocklists = blocklists
        self.sessions = sessions
        self.settings = settings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        blocklists = try c.decodeIfPresent([Blocklist].self, forKey: .blocklists) ?? []
        sessions = try c.decodeIfPresent([FocusSession].self, forKey: .sessions) ?? []
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        lastBreakEnd = try c.decodeIfPresent(Date.self, forKey: .lastBreakEnd)
        if version < 2 { addIfMissing(Presets.gaming(id: Self.migratedGamingID)) }
        if version < 3 {
            addIfMissing(Presets.socialMedia(id: Self.migratedSocialMediaID))
            addIfMissing(Presets.shopping(id: Self.migratedShoppingID))
            if let i = blocklists.firstIndex(where: { $0.name == "Everything" }) {
                var list = blocklists[i]
                let added = Presets.addedToEverything
                let sites = Set(list.websites.map(\.pattern)), exceptions = Set(list.exceptions.map(\.pattern))
                let apps = Set(list.apps.map(\.value))
                list.websites += added.sites.filter { !sites.contains($0) }.map { WebRule($0) }
                list.exceptions += added.exceptions.filter { !exceptions.contains($0) }.map { WebRule($0) }
                list.apps += added.apps.filter { !apps.contains($0.bundleID) }.map { AppRule.bundle($0.bundleID, name: $0.name) }
                blocklists[i] = list
            }
        }
        version = Self.currentVersion
        ensureOneOnHome()
    }

    /// Adds a built-in list just before Everything, unless one with its name is already there.
    private mutating func addIfMissing(_ list: Blocklist) {
        guard !blocklists.contains(where: { $0.name == list.name }) else { return }
        let at = blocklists.firstIndex { $0.name == "Everything" } ?? blocklists.endIndex
        blocklists.insert(list, at: at)
    }

    /// A fresh config with every built-in list.
    public static func initial() -> LockedOutConfig {
        LockedOutConfig(blocklists: Presets.builtIn.map { $0.make() })
    }

    public func blocklist(_ id: UUID) -> Blocklist? { blocklists.first { $0.id == id } }

    /// There must always be at least one blocklist, so the last one can't be deleted.
    public func canDeleteBlocklist(_ id: UUID) -> Bool { blocklists.count > 1 && blocklist(id) != nil }

    /// At least one blocklist must stay on Home, so the last one shown there can't be hidden.
    public func canHideFromHome(_ id: UUID) -> Bool { blocklists.contains { $0.id != id && $0.showOnHome } }

    /// Puts the first blocklist back on Home if none is shown there.
    public mutating func ensureOneOnHome() {
        guard !blocklists.isEmpty, !blocklists.contains(where: \.showOnHome) else { return }
        blocklists[0].showOnHome = true
    }

    /// The block running now that can't be ended early, if any.
    public func lockedSession(at now: Date) -> FocusSession? {
        sessions.filter { $0.enforced && $0.start <= now && now < $0.end }.max { $0.end < $1.end }
    }

    /// Only one block started by hand runs at a time: starting one ends the block that's
    /// running, so starting again just restarts the timer. Daily limits keep running. Refused
    /// (returns false) while a locked block is running.
    @discardableResult
    public mutating func startSession(_ session: FocusSession, now: Date) -> Bool {
        guard lockedSession(at: now) == nil else { return false }
        for i in sessions.indices where !sessions[i].isDailyLimit && sessions[i].isRunning(at: now) {
            sessions[i].end = now
        }
        sessions.append(session)
        return true
    }

    @discardableResult
    public mutating func endSession(_ id: UUID, now: Date, reason: String = "") -> Bool {
        guard settings.acceptsReason(reason), let i = sessions.firstIndex(where: { $0.id == id }),
              sessions[i].canEnd, sessions[i].isRunning(at: now) else { return false }
        sessions[i].end = now
        return true
    }

    // MARK: Breaks

    /// When the next break can start (nil = now).
    public func nextBreakAllowed(at now: Date) -> Date? {
        guard let last = lastBreakEnd else { return nil }
        let next = last.addingTimeInterval(settings.breakInterval)
        return next > now ? next : nil
    }

    /// Whether `id` can go on a break now: it's running, not locked or a daily limit, not
    /// already on a break, and the time between breaks has passed.
    public func canTakeBreak(_ id: UUID, at now: Date) -> Bool {
        guard let s = sessions.first(where: { $0.id == id }), s.canEnd, s.isRunning(at: now), !s.isOnBreak(at: now) else { return false }
        return nextBreakAllowed(at: now) == nil
    }

    /// Stops blocking `id` for `minutes`; it starts again by itself after. Returns false if
    /// a break isn't allowed now (see `canTakeBreak`).
    @discardableResult
    public mutating func startBreak(_ id: UUID, minutes: Int, now: Date, reason: String = "") -> Bool {
        guard settings.acceptsReason(reason), AppSettings.breakLengthChoices.contains(minutes), canTakeBreak(id, at: now),
              let i = sessions.firstIndex(where: { $0.id == id }) else { return false }
        let end = min(sessions[i].end, now.addingTimeInterval(TimeInterval(minutes * 60)))
        sessions[i].breakStart = now
        sessions[i].breakEnd = end
        lastBreakEnd = end
        return true
    }

    /// End Break: blocking starts again now. The wait for the next break counts from now.
    public mutating func endBreak(_ id: UUID, now: Date) {
        guard let i = sessions.firstIndex(where: { $0.id == id }), sessions[i].isOnBreak(at: now) else { return }
        sessions[i].breakEnd = now
        lastBreakEnd = now
    }

    /// The running block a blocklist's daily limit started, if any.
    public func dailyLimitSession(for listID: UUID, at now: Date) -> FocusSession? {
        sessions.first { $0.isDailyLimit && $0.blocklistIDs == [listID] && $0.isRunning(at: now) }
    }

    /// Blocks a list until midnight because its daily limit ran out. Returns false if it's
    /// already blocked for that reason or the list doesn't exist.
    @discardableResult
    public mutating func startDailyLimit(for listID: UUID, now: Date, calendar: Calendar = .current) -> Bool {
        guard let list = blocklist(listID), dailyLimitSession(for: listID, at: now) == nil,
              let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return false }
        sessions.append(FocusSession(name: "\(list.name) daily limit", blocklistIDs: [listID], start: now, end: midnight,
                                     isDailyLimit: true))
        return true
    }

    /// Drops sessions that ended more than a day ago.
    public mutating func pruneSessions(now: Date) {
        sessions.removeAll { $0.end < now.addingTimeInterval(-86_400) }
    }
}
