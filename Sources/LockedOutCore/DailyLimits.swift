import Foundation

/// Today's time on each blocklist that has a daily limit. Starts over at midnight.
public struct DailyLimitUsage: Codable, Hashable, Sendable {
    /// `UsageStats.dayKey` of the day the seconds belong to.
    public var day: String
    public var seconds: [UUID: TimeInterval]

    public init(day: String = "", seconds: [UUID: TimeInterval] = [:]) {
        self.day = day
        self.seconds = seconds
    }

    /// Seconds used today on `listID` (zero once the day has changed).
    public func used(_ listID: UUID, at now: Date, calendar: Calendar = .current) -> TimeInterval {
        day == UsageStats.dayKey(now, calendar: calendar) ? seconds[listID] ?? 0 : 0
    }

    public mutating func add(_ value: TimeInterval, to listID: UUID, at now: Date, calendar: Calendar = .current) {
        rollOver(now, calendar: calendar)
        seconds[listID, default: 0] += value
    }

    /// Starts a new day if `now` is on a different one. Returns true if anything was cleared.
    @discardableResult
    public mutating func rollOver(_ now: Date, calendar: Calendar = .current) -> Bool {
        let key = UsageStats.dayKey(now, calendar: calendar)
        guard day != key else { return false }
        day = key
        let had = !seconds.isEmpty
        seconds = [:]
        return had
    }
}

/// Decides which limited blocklists the app (and page) in front count toward. Build once per
/// config change: it compiles the lists' website rules.
public struct DailyLimitMatcher: Sendable {
    public struct Entry: Sendable {
        public let list: Blocklist
        public let limit: TimeInterval
        let web: WebPolicyMatcher
    }

    public let entries: [Entry]

    public init(blocklists: [Blocklist]) {
        entries = blocklists.compactMap { list in
            guard let minutes = list.dailyLimitMinutes, minutes > 0, !list.isEmpty else { return nil }
            let source = ActiveSource(id: list.id, kind: .session, name: list.name, until: nil, enforced: false)
            return Entry(list: list, limit: TimeInterval(minutes) * 60,
                         web: WebPolicyMatcher(groups: [PolicyGroup(source: source, blocklist: list)]))
        }
    }

    public var isEmpty: Bool { entries.isEmpty }
    /// Some limited list has websites or keywords, so the front browser's page is needed.
    public var needsPages: Bool { entries.contains { !$0.web.isEmpty } }

    /// The lists whose apps or sites are in use: the front app is one of its apps, or the
    /// front browser's page is one of its sites (exceptions don't count).
    public func lists(app: AppIdentity, url: String?, title: String? = nil) -> [Blocklist] {
        let protected = ProcessSafety.isProtected(bundleID: app.bundleID, path: app.path)
        return entries.filter { e in
            if !protected, e.list.apps.contains(where: { $0.matches(app) }) { return true }
            if let url, !e.web.isEmpty, e.web.evaluate(url: url, title: title).isBlocked { return true }
            return false
        }.map(\.list)
    }
}
