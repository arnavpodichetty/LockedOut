import Foundation

/// An enforced-mode snapshot owned by the root daemon. Config edits can't weaken it, and it
/// can't be removed before `until`.
public struct EnforcedLock: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// The user whose session this lock applies to.
    public var ownerUID: UInt32
    public var createdAt: Date
    public var until: Date
    public var reason: String
    public var policy: ActivePolicy

    public init(id: UUID, ownerUID: UInt32, createdAt: Date, until: Date, reason: String, policy: ActivePolicy) {
        self.id = id
        self.ownerUID = ownerUID
        self.createdAt = createdAt
        self.until = until
        self.reason = reason
        // Every source inside a lock is enforced and ends no later than the lock.
        var p = policy
        let lockSource = ActiveSource(id: id, kind: .lock, name: reason, until: until, enforced: true)
        p.sources = [lockSource]
        p.groups = p.groups.map { g in var g = g; g.source = lockSource; return g }
        self.policy = p
    }

    public func isActive(at date: Date) -> Bool { date < until }
}

public enum LockError: Error, Equatable, Sendable, CustomStringConvertible {
    case alreadyEnded
    case tooLong(max: TimeInterval)
    case emptyPolicy

    public var description: String {
        switch self {
        case .alreadyEnded: "The lock’s end time has already passed."
        case .tooLong(let max): "Locks can last at most \(Int(max / 86_400)) days."
        case .emptyPolicy: "There is nothing to lock."
        }
    }
}

/// The daemon's set of locks, with the rules that keep them from being weakened.
public struct LockBook: Codable, Hashable, Sendable {
    public static let maxDuration: TimeInterval = 31 * 86_400
    /// Wall-clock jumps larger than this (beyond real elapsed time) are treated as tampering.
    public static let clockJumpTolerance: TimeInterval = 120

    public var locks: [EnforcedLock]

    public init(locks: [EnforcedLock] = []) { self.locks = locks }

    /// Adds a lock. An existing lock with the same id can only be extended and gain rules, never lose them.
    public mutating func add(_ lock: EnforcedLock, now: Date) throws(LockError) {
        guard lock.until > now else { throw .alreadyEnded }
        guard lock.until.timeIntervalSince(now) <= Self.maxDuration + 60 else { throw .tooLong(max: Self.maxDuration) }
        guard !lock.policy.groups.isEmpty else { throw .emptyPolicy }

        if let i = locks.firstIndex(where: { $0.id == lock.id }) {
            var existing = locks[i]
            existing.until = max(existing.until, lock.until)
            var merged = existing.policy
            merged.merge(lock.policy)
            existing = EnforcedLock(id: existing.id, ownerUID: existing.ownerUID, createdAt: existing.createdAt,
                                    until: existing.until, reason: existing.reason, policy: merged)
            locks[i] = existing
        } else {
            locks.append(lock)
        }
    }

    /// Removes locks that have ended. Returns true if anything changed.
    @discardableResult
    public mutating func prune(now: Date) -> Bool {
        let before = locks.count
        locks.removeAll { !$0.isActive(at: now) }
        return locks.count != before
    }

    public func active(for uid: UInt32, at date: Date) -> [EnforcedLock] {
        locks.filter { $0.ownerUID == uid && $0.isActive(at: date) }
    }

    /// If the wall clock moved forward more than real time did (someone set the clock ahead),
    /// push every lock's end out by the difference so the jump doesn't end locks early.
    /// Returns the amount compensated.
    @discardableResult
    public mutating func compensateClockJump(wallDelta: TimeInterval, monotonicDelta: TimeInterval) -> TimeInterval {
        let skew = wallDelta - monotonicDelta
        guard skew > Self.clockJumpTolerance, !locks.isEmpty else { return 0 }
        for i in locks.indices { locks[i].until.addTimeInterval(skew) }
        for i in locks.indices {
            locks[i].policy.sources = locks[i].policy.sources.map { var s = $0; s.until = locks[i].until; return s }
            locks[i].policy.groups = locks[i].policy.groups.map { var g = $0; g.source.until = locks[i].until; return g }
        }
        return skew
    }
}

/// A request dropped by the app into ~/Library/Application Support/LockedOut/requests/.
/// Requests can only add restrictions (or ask for cleanup when nothing is locked), so the
/// daemon accepts them from the console user without further authentication.
public enum DaemonRequest: Codable, Hashable, Sendable {
    /// Create or extend an enforced lock.
    case lock(EnforcedLock)
    /// Remove the /etc/hosts section and the daemon's data before the app unregisters it.
    /// Refused while any lock is active.
    case prepareUninstall
}
