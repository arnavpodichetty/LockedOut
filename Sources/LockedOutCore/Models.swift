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

    public init(id: UUID = UUID(), name: String, symbol: String = "nosign", websites: [WebRule] = [],
                exceptions: [WebRule] = [], apps: [AppRule] = [], keywords: [String] = [],
                method: BlockMethod = .close, includeBackgroundProcesses: Bool = false) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.websites = websites
        self.exceptions = exceptions
        self.apps = apps
        self.keywords = keywords
        self.method = method
        self.includeBackgroundProcesses = includeBackgroundProcesses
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
    }

    public var isEmpty: Bool { websites.isEmpty && apps.isEmpty && keywords.isEmpty }
}

/// A timed block started by hand from the menu bar.
public struct FocusSession: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var blocklistIDs: [UUID]
    public var start: Date
    public var end: Date
    public var enforced: Bool

    /// The longest block that can be started by hand.
    public static let maximumDuration: TimeInterval = 14 * 24 * 3600

    public init(id: UUID = UUID(), name: String, blocklistIDs: [UUID], start: Date, end: Date,
                enforced: Bool = false) {
        self.id = id
        self.name = name
        self.blocklistIDs = blocklistIDs
        self.start = start
        self.end = end
        self.enforced = enforced
    }
}

public enum UnreadableBrowserPolicy: String, Codable, Sendable, CaseIterable {
    /// Warn, count down 10 seconds, then quit the browser (only while something is active).
    case quitAfterWarning
    /// Only warn.
    case warnOnly
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var unreadableBrowserPolicy: UnreadableBrowserPolicy = .quitAfterWarning
    public var showHUD = true
    /// Turn off notifications and Dock badges for blocked apps while they're blocked.
    public var hideBlockedNotifications = true
    public var trackUsage = true
    /// Salted hash of the optional settings password. Nil = no password.
    public var passwordHash: String?
    public var onboardingComplete = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        unreadableBrowserPolicy = try c.decodeIfPresent(UnreadableBrowserPolicy.self, forKey: .unreadableBrowserPolicy) ?? d.unreadableBrowserPolicy
        showHUD = try c.decodeIfPresent(Bool.self, forKey: .showHUD) ?? d.showHUD
        hideBlockedNotifications = try c.decodeIfPresent(Bool.self, forKey: .hideBlockedNotifications) ?? d.hideBlockedNotifications
        trackUsage = try c.decodeIfPresent(Bool.self, forKey: .trackUsage) ?? d.trackUsage
        passwordHash = try c.decodeIfPresent(String.self, forKey: .passwordHash)
        onboardingComplete = try c.decodeIfPresent(Bool.self, forKey: .onboardingComplete) ?? d.onboardingComplete
    }
}

/// Everything the user configures. Stored in ~/Library/Application Support/LockedOut/config.json.
public struct LockedOutConfig: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var blocklists: [Blocklist]
    public var sessions: [FocusSession]
    public var settings: AppSettings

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
    }

    /// A fresh config with the built-in Messaging, Entertainment and Everything lists.
    public static func initial() -> LockedOutConfig {
        LockedOutConfig(blocklists: [Presets.messaging(), Presets.entertainment(), Presets.everything()])
    }

    public func blocklist(_ id: UUID) -> Blocklist? { blocklists.first { $0.id == id } }

    /// The block running now that can't be ended early, if any.
    public func lockedSession(at now: Date) -> FocusSession? {
        sessions.filter { $0.enforced && $0.start <= now && now < $0.end }.max { $0.end < $1.end }
    }

    /// Only one block runs at a time: starting one ends the block that's running, so starting
    /// again just restarts the timer. Refused (returns false) while a locked block is running.
    @discardableResult
    public mutating func startSession(_ session: FocusSession, now: Date) -> Bool {
        guard lockedSession(at: now) == nil else { return false }
        for i in sessions.indices where sessions[i].start <= now && now < sessions[i].end {
            sessions[i].end = now
        }
        sessions.append(session)
        return true
    }

    /// Drops sessions that ended more than a day ago.
    public mutating func pruneSessions(now: Date) {
        sessions.removeAll { $0.end < now.addingTimeInterval(-86_400) }
    }
}
