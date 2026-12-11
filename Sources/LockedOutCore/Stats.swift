import Foundation
import CryptoKit

/// Daily usage statistics, kept for 60 days in ~/Library/Application Support/LockedOut/stats.json.
public struct UsageStats: Codable, Hashable, Sendable {
    public struct Day: Codable, Hashable, Sendable {
        /// Foreground seconds per app name.
        public var apps: [String: TimeInterval] = [:]
        /// Foreground seconds per website (host without www).
        public var sites: [String: TimeInterval] = [:]
        /// Seconds during which a block was running.
        public var focusSeconds: TimeInterval = 0
        /// Times an app or page was blocked.
        public var blocks: Int = 0
        public init() {}

        public var activeSeconds: TimeInterval { apps.values.reduce(0, +) }

        public func top(_ which: KeyPath<Day, [String: TimeInterval]>, _ n: Int) -> [(name: String, seconds: TimeInterval)] {
            self[keyPath: which].sorted { $0.value > $1.value }.prefix(n).map { ($0.key, $0.value) }
        }
    }

    /// Keyed by `dayKey`.
    public var days: [String: Day] = [:]
    public static let keepDays = 60

    public init() {}

    /// Local day, "yyyy-MM-dd".
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public func day(_ date: Date, calendar: Calendar = .current) -> Day {
        days[UsageStats.dayKey(date, calendar: calendar)] ?? Day()
    }

    public mutating func update(_ date: Date, calendar: Calendar = .current, _ change: (inout Day) -> Void) {
        let key = UsageStats.dayKey(date, calendar: calendar)
        var d = days[key] ?? Day()
        change(&d)
        days[key] = d
    }

    /// The last `count` days ending at `date`, oldest first.
    public func recent(_ count: Int, endingAt date: Date, calendar: Calendar = .current) -> [(date: Date, day: Day)] {
        let start = calendar.startOfDay(for: date)
        return (0..<count).reversed().compactMap { offset in
            guard let d = calendar.date(byAdding: .day, value: -offset, to: start) else { return nil }
            return (d, day(d, calendar: calendar))
        }
    }

    public mutating func prune(now: Date, calendar: Calendar = .current) {
        guard let cutoff = calendar.date(byAdding: .day, value: -Self.keepDays, to: calendar.startOfDay(for: now)) else { return }
        let cutoffKey = UsageStats.dayKey(cutoff, calendar: calendar)
        days = days.filter { $0.key >= cutoffKey }
    }
}

/// Salted SHA-256 for the optional settings password. This is a speed bump against
/// impulsive changes, not a security boundary: the config file is the user's own.
public enum PasswordHasher {
    public static func hash(_ password: String, salt: String = UUID().uuidString) -> String {
        let digest = SHA256.hash(data: Data((salt + ":" + password).utf8))
        return salt + "$" + digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func verify(_ password: String, against stored: String) -> Bool {
        guard let sep = stored.firstIndex(of: "$") else { return false }
        let salt = String(stored[..<sep])
        return hash(password, salt: salt) == stored
    }
}
