import Foundation

/// Something that is currently blocking: a block started by hand, or an enforced lock.
public struct ActiveSource: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case session, lock }
    public var id: UUID
    public var kind: Kind
    public var name: String
    /// When the current blocking state ends (nil = open-ended).
    public var until: Date?
    public var enforced: Bool

    public init(id: UUID, kind: Kind, name: String, until: Date?, enforced: Bool) {
        self.id = id
        self.kind = kind
        self.name = name
        self.until = until
        self.enforced = enforced
    }
}

/// One blocklist as applied by one source. Exceptions only override blocks in the same
/// group, so a config edit can never weaken a block that came from an enforced lock.
public struct PolicyGroup: Codable, Hashable, Sendable {
    public var source: ActiveSource
    public var blocklistID: UUID
    public var blocklistName: String
    /// Sites to block.
    public var webRules: [WebRule]
    public var exceptions: [WebRule]
    public var keywords: [String]
    public var apps: [AppRule]
    public var method: BlockMethod
    public var includeBackgroundProcesses: Bool

    public init(source: ActiveSource, blocklist: Blocklist) {
        self.source = source
        self.blocklistID = blocklist.id
        self.blocklistName = blocklist.name
        self.webRules = blocklist.websites
        self.exceptions = blocklist.exceptions
        self.keywords = blocklist.keywords.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
        self.apps = blocklist.apps
        self.method = blocklist.method
        self.includeBackgroundProcesses = blocklist.includeBackgroundProcesses
    }
}

/// Everything that should be blocked right now.
public struct ActivePolicy: Codable, Hashable, Sendable {
    public var groups: [PolicyGroup]
    public var sources: [ActiveSource]

    public init(groups: [PolicyGroup] = [], sources: [ActiveSource] = []) {
        self.groups = groups
        self.sources = sources
    }

    public var isActive: Bool { !sources.isEmpty }
    public var isEnforced: Bool { sources.contains { $0.enforced } }
    public var enforcedUntil: Date? { sources.filter(\.enforced).compactMap(\.until).max() }
    /// The latest end among active sources, for "Blocked until 3:00 PM".
    public var blockedUntil: Date? { sources.compactMap(\.until).max() }

    /// App rules with the method that applies. When several groups match one app, Force Quit wins.
    public func appBlock(for app: AppIdentity) -> AppBlockMatch? {
        if ProcessSafety.isProtected(bundleID: app.bundleID, path: app.path) { return nil }
        var best: AppBlockMatch?
        for group in groups {
            for rule in group.apps where rule.matches(app) {
                let match = AppBlockMatch(rule: rule, method: group.method, includeBackgroundProcesses: group.includeBackgroundProcesses,
                                          sourceName: group.source.name, until: group.source.until)
                if best == nil || (best!.method == .close && match.method == .kill) {
                    best = match
                } else if best!.method == match.method {
                    best!.includeBackgroundProcesses = best!.includeBackgroundProcesses || match.includeBackgroundProcesses
                }
            }
        }
        return best
    }

    public mutating func merge(_ other: ActivePolicy) {
        for g in other.groups where !groups.contains(g) { groups.append(g) }
        for s in other.sources where !sources.contains(where: { $0.id == s.id }) { sources.append(s) }
    }
}

public struct AppBlockMatch: Hashable, Sendable {
    public var rule: AppRule
    public var method: BlockMethod
    public var includeBackgroundProcesses: Bool
    public var sourceName: String
    public var until: Date?
}

public enum PolicyEngine {
    /// Computes what is blocked at `date` from the user's config and the daemon's locks.
    public static func evaluate(config: LockedOutConfig, locks: [EnforcedLock] = [],
                                at date: Date) -> ActivePolicy {
        var policy = ActivePolicy()

        // A block on a break blocks nothing until the break ends.
        for session in config.sessions where session.isBlocking(at: date) {
            let source = ActiveSource(id: session.id, kind: .session, name: session.name, until: session.end, enforced: session.enforced)
            add(source: source, blocklistIDs: session.blocklistIDs, config: config, to: &policy)
        }

        for lock in locks where lock.isActive(at: date) {
            policy.merge(lock.policy)
        }
        return policy
    }

    private static func add(source: ActiveSource, blocklistIDs: [UUID], config: LockedOutConfig, to policy: inout ActivePolicy) {
        let lists = blocklistIDs.compactMap(config.blocklist)
        guard !lists.isEmpty else { return }
        for list in lists { policy.groups.append(PolicyGroup(source: source, blocklist: list)) }
        policy.sources.append(source)
    }

    /// The policy for a single source, used to snapshot enforced blocks into locks.
    public static func policy(forSource id: UUID, in full: ActivePolicy) -> ActivePolicy {
        ActivePolicy(groups: full.groups.filter { $0.source.id == id },
                     sources: full.sources.filter { $0.id == id })
    }

    /// The next moment after `date` at which the policy may change. Callers schedule one
    /// timer for this instead of polling.
    public static func nextTransition(config: LockedOutConfig, locks: [EnforcedLock] = [],
                                      after date: Date) -> Date? {
        var candidates: [Date] = []
        for s in config.sessions {
            candidates.append(s.start)
            candidates.append(s.end)
            if let b = s.breakStart { candidates.append(b) }
            if let b = s.breakEnd { candidates.append(b) }
        }
        for l in locks { candidates.append(l.until) }
        return candidates.filter { $0 > date }.min()
    }
}
