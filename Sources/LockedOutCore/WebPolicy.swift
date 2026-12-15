import Foundation

/// Why a page was blocked.
public struct WebBlockReason: Hashable, Sendable, Codable {
    public enum Cause: Hashable, Sendable, Codable {
        case rule(WebRule)
        case keyword(String)
    }
    public var cause: Cause
    public var blocklistName: String
    public var sourceName: String
    public var until: Date?

    /// One line for the block page, e.g. "Path prefix: youtube.com/shorts".
    public var summary: String {
        switch cause {
        case .rule(let r): "\(r.kind.label): \(r.pattern)"
        case .keyword(let k): "Keyword: \(k)"
        }
    }
}

public enum WebVerdict: Hashable, Sendable {
    case allowed
    case allowedByException(WebRule)
    case blocked(WebBlockReason)

    public var isBlocked: Bool { if case .blocked = self { true } else { false } }
}

/// Matches URLs and page titles against an `ActivePolicy`. Build once per policy change.
public struct WebPolicyMatcher: Sendable {
    struct Group: Sendable {
        let policyGroup: PolicyGroup
        let rules: [CompiledWebRule]
        let exceptions: [CompiledWebRule]
        let keywords: [String]
    }

    private let groups: [Group]
    /// URLs that are never blocked (the block page itself).
    public static let blockPagePrefix = "lockedout-block"

    public init(policy: ActivePolicy) {
        groups = policy.groups.map {
            Group(policyGroup: $0, rules: $0.webRules.map(CompiledWebRule.init), exceptions: $0.exceptions.map(CompiledWebRule.init),
                  keywords: $0.keywords.map { $0.lowercased() })
        }
    }

    public init(groups: [PolicyGroup]) {
        self.init(policy: ActivePolicy(groups: groups))
    }

    public var isEmpty: Bool { groups.allSatisfy { $0.rules.isEmpty && $0.keywords.isEmpty } }

    /// Decides whether the page at `rawURL` (with optional `title`) is allowed.
    public func evaluate(url rawURL: String, title: String? = nil) -> WebVerdict {
        guard let url = NormalizedURL(rawURL), url.isWeb else { return .allowed }
        if url.host == "localhost" && url.path == "/" + Self.blockPagePrefix { return .allowed }
        lazy var lowerTitle = title?.lowercased()
        lazy var normalized = url.matchString
        lazy var decodedRaw = NormalizedURL.decode(rawURL.replacingOccurrences(of: "+", with: " ")).lowercased()

        var exception: WebRule?
        for g in groups {
            let reason = { (cause: WebBlockReason.Cause) in
                WebBlockReason(cause: cause, blocklistName: g.policyGroup.blocklistName,
                               sourceName: g.policyGroup.source.name, until: g.policyGroup.source.until)
            }
            // Exceptions beat blocks within the same group.
            if let e = g.exceptions.first(where: { $0.matches(url) }) {
                exception = exception ?? e.rule
                continue
            }
            if let r = g.rules.first(where: { $0.matches(url) }) { return .blocked(reason(.rule(r.rule))) }
            if let k = g.keywords.first(where: { normalized.contains($0) || decodedRaw.contains($0) || (lowerTitle?.contains($0) ?? false) }) {
                return .blocked(reason(.keyword(k)))
            }
        }
        if let exception { return .allowedByException(exception) }
        return .allowed
    }
}

