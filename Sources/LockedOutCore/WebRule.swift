import Foundation

/// How a website rule's pattern is interpreted.
public enum WebRuleKind: String, Codable, Sendable, CaseIterable, Identifiable {
    /// `reddit.com`: the domain and all of its subdomains.
    case wholeSite
    /// `*.reddit.com`: subdomains only (not reddit.com itself).
    case subdomainsOnly
    /// `https://www.youtube.com/feed/trending`: exactly this page. Query parameters in the
    /// pattern must all be present; other parameters are ignored.
    case exactPage
    /// `youtube.com/shorts`: this path and everything below it.
    case pathPrefix
    /// `*.reddit.com/r/*/comments/*`: `*` matches anything.
    case wildcard
    /// `google.com/search?*q=*reddit*`: page plus a pattern for the query string.
    case query
    /// Advanced: a regular expression matched against `host/path?query`.
    case regex

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .wholeSite: "Whole site"
        case .subdomainsOnly: "Subdomains only"
        case .exactPage: "Exact page"
        case .pathPrefix: "Path prefix"
        case .wildcard: "Wildcard"
        case .query: "Query match"
        case .regex: "Regular expression"
        }
    }

    public var example: String {
        switch self {
        case .wholeSite: "reddit.com"
        case .subdomainsOnly: "*.reddit.com"
        case .exactPage: "https://www.youtube.com/feed/trending"
        case .pathPrefix: "youtube.com/shorts"
        case .wildcard: "*.reddit.com/r/*/comments/*"
        case .query: "google.com/search?*q=*reddit*"
        case .regex: "regex:^youtube\\.com/watch\\?.*list="
        }
    }

    public var explanation: String {
        switch self {
        case .wholeSite: "The site and all of its subdomains."
        case .subdomainsOnly: "Only subdomains, not the main site."
        case .exactPage: "Only this page. Extra query parameters are ignored."
        case .pathPrefix: "This page and every page under it."
        case .wildcard: "* matches any text, including slashes."
        case .query: "A page whose query string matches the pattern after ?."
        case .regex: "A regular expression matched against host/path?query."
        }
    }
}

public struct WebRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var pattern: String
    public var kind: WebRuleKind

    public init(id: UUID = UUID(), _ pattern: String, kind: WebRuleKind? = nil) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.kind = kind ?? WebRule.detectKind(trimmed)
        self.pattern = WebRule.stripRegexPrefix(trimmed, kind: self.kind)
    }

    /// Guesses the rule kind from what the user typed.
    public static func detectKind(_ raw: String) -> WebRuleKind {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        if lower.hasPrefix("regex:") || (s.count > 2 && s.hasPrefix("/") && s.hasSuffix("/")) { return .regex }
        let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        let body = hasScheme ? String(s[s.range(of: "://")!.upperBound...]) : s
        let hostEnd = body.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? body.endIndex
        let host = body[..<hostEnd]
        var rest = String(body[hostEnd...])
        while rest.hasSuffix("/") { rest.removeLast() }

        if rest.contains("?") { return .query }
        if body.contains("*") {
            if rest.isEmpty, host.hasPrefix("*."), !host.dropFirst(2).contains("*") { return .subdomainsOnly }
            return .wildcard
        }
        if hasScheme { return .exactPage }
        if !rest.isEmpty { return .pathPrefix }
        return .wholeSite
    }

    static func stripRegexPrefix(_ s: String, kind: WebRuleKind) -> String {
        guard kind == .regex else { return s }
        if s.lowercased().hasPrefix("regex:") {
            return String(s.dropFirst("regex:".count)).trimmingCharacters(in: .whitespaces)
        }
        if s.count > 2, s.hasPrefix("/"), s.hasSuffix("/") { return String(s.dropFirst().dropLast()) }
        return s
    }

    /// A human-readable problem with this rule, or nil if it is valid.
    public var validationError: String? {
        let compiled = CompiledWebRule(self)
        return compiled.error
    }

    /// The domain for whole-site rules (normalized), else nil.
    public var wholeSiteDomain: String? {
        guard kind == .wholeSite else { return nil }
        return NormalizedURL(pattern)?.host
    }
}

/// A rule pre-processed for fast repeated matching.
public struct CompiledWebRule: Sendable {
    public let rule: WebRule
    public let error: String?
    private let matcher: Matcher

    private enum Matcher: Sendable {
        case never
        case domain(String)                        // host == d || host ends with .d
        case subdomains(String)                    // host ends with .d
        case exact(host: String, path: String, params: [ParamPattern])
        case prefix(host: String, path: String)
        case query(hostPath: HostPathMatcher, query: QueryMatcher)
        case regex(NSRegularExpressionBox)
    }

    struct ParamPattern: Sendable {
        let name: String
        let value: String   // "" means "present with any value"
    }

    enum HostPathMatcher: Sendable {
        case glob(Glob)
        case hostAndPath(host: String, path: String)   // empty path = any path
    }

    enum QueryMatcher: Sendable {
        case glob(Glob)
        case params([ParamPattern])
    }

    public init(_ rule: WebRule) {
        self.rule = rule
        let p = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else {
            self.matcher = .never; self.error = "Enter a website or URL."; return
        }

        switch rule.kind {
        case .wholeSite:
            if let n = NormalizedURL(p), Self.isPlausibleHost(n.host) {
                self.matcher = .domain(n.host); self.error = nil
            } else {
                self.matcher = .never; self.error = "“\(p)” isn’t a valid website."
            }

        case .subdomainsOnly:
            var body = p.lowercased()
            if body.hasPrefix("*.") { body.removeFirst(2) }
            if let n = NormalizedURL(body), Self.isPlausibleHost(n.host) {
                self.matcher = .subdomains(n.host); self.error = nil
            } else {
                self.matcher = .never; self.error = "Use the form *.example.com."
            }

        case .exactPage:
            if let n = NormalizedURL(p), Self.isPlausibleHost(n.host) {
                self.matcher = .exact(host: n.host, path: n.path, params: Self.params(n.query)); self.error = nil
            } else {
                self.matcher = .never; self.error = "“\(p)” isn’t a valid URL."
            }

        case .pathPrefix:
            if let n = NormalizedURL(p), Self.isPlausibleHost(n.host) {
                self.matcher = .prefix(host: n.host, path: n.path); self.error = nil
            } else {
                self.matcher = .never; self.error = "Use the form example.com/path."
            }

        case .wildcard:
            let (hostPath, query) = Self.splitPattern(p)
            let regexHostPath = Self.wildcardHostPathRegex(hostPath)
            var re = regexHostPath
            if let query { re += "\\?" + Self.globToRegexBody(query) }
            if let compiled = try? NSRegularExpression(pattern: "^" + re + "$", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                self.matcher = .regex(NSRegularExpressionBox(compiled, includeQuery: query != nil)); self.error = nil
            } else {
                self.matcher = .never; self.error = "This wildcard pattern can’t be used."
            }

        case .query:
            let (hostPath, query) = Self.splitPattern(p)
            let hp: HostPathMatcher
            if hostPath.contains("*") {
                hp = .glob(Glob(Self.normalizedPatternHostPath(hostPath)))
            } else if let n = NormalizedURL(hostPath), Self.isPlausibleHost(n.host) {
                hp = .hostAndPath(host: n.host, path: n.path)
            } else {
                self.matcher = .never; self.error = "Use the form example.com/page?name=value."; return
            }
            let q = NormalizedURL.decode((query ?? "").replacingOccurrences(of: "+", with: " ")).lowercased()
            let qm: QueryMatcher = q.contains("*") ? .glob(Glob(q)) : .params(Self.params(q))
            self.matcher = .query(hostPath: hp, query: qm); self.error = nil

        case .regex:
            do {
                let re = try NSRegularExpression(pattern: p, options: [.caseInsensitive])
                self.matcher = .regex(NSRegularExpressionBox(re, includeQuery: true)); self.error = nil
            } catch {
                self.matcher = .never; self.error = "This regular expression isn’t valid."
            }
        }
    }

    public func matches(_ url: NormalizedURL) -> Bool {
        guard url.isWeb else { return false }
        switch matcher {
        case .never:
            return false
        case .domain(let d):
            return Self.hostMatchesDomain(url.host, d)
        case .subdomains(let d):
            return url.host.hasSuffix("." + d)
        case .exact(let host, let path, let params):
            return url.host == host && url.path == path && Self.paramsMatch(params, in: url)
        case .prefix(let host, let path):
            guard Self.hostMatchesDomain(url.host, host) else { return false }
            return path.isEmpty || url.path == path || url.path.hasPrefix(path + "/")
        case .query(let hp, let qm):
            switch hp {
            case .glob(let g):
                guard g.matches(url.hostAndPath) else { return false }
            case .hostAndPath(let host, let path):
                guard Self.hostMatchesDomain(url.host, host) else { return false }
                if !path.isEmpty && url.path != path { return false }
            }
            switch qm {
            case .glob(let g): return g.matches(url.query)
            case .params(let params): return !url.query.isEmpty && Self.paramsMatch(params, in: url)
            }
        case .regex(let box):
            return box.matches(box.includeQuery ? url.matchString : url.hostAndPath)
        }
    }

    // MARK: Helpers

    public static func hostMatchesDomain(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    static func isPlausibleHost(_ host: String) -> Bool {
        guard !host.isEmpty, !host.contains("*"), !host.contains(" ") else { return false }
        return host.contains(".") || host == "localhost" || host.hasPrefix("[")
    }

    static func params(_ query: String) -> [ParamPattern] {
        NormalizedURL.parseQuery(query).map { ParamPattern(name: $0.name, value: $0.value) }
    }

    static func paramsMatch(_ patterns: [ParamPattern], in url: NormalizedURL) -> Bool {
        guard !patterns.isEmpty else { return true }
        let items = url.queryItems
        return patterns.allSatisfy { p in
            items.contains { $0.name == p.name && (p.value.isEmpty || $0.value == p.value) }
        }
    }

    /// Splits `host/path?query` into the part before `?` and the query (nil if no `?`).
    static func splitPattern(_ p: String) -> (String, String?) {
        var s = p
        if s.lowercased().hasPrefix("https://") { s.removeFirst(8) }
        else if s.lowercased().hasPrefix("http://") { s.removeFirst(7) }
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        guard let q = s.firstIndex(of: "?") else { return (s, nil) }
        return (String(s[..<q]), String(s[s.index(after: q)...]))
    }

    /// Lowercases, strips scheme/www/trailing slash, decodes, keeping `*`.
    static func normalizedPatternHostPath(_ s: String) -> String {
        var body = NormalizedURL.decode(s).lowercased()
        if let r = body.range(of: "://") { body = String(body[r.upperBound...]) }
        let hostEnd = body.firstIndex(of: "/") ?? body.endIndex
        var host = String(body[..<hostEnd])
        var path = String(body[hostEnd...])
        if let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isNumber) {
            host = String(host[..<colon])
        }
        host = NormalizedURL.stripMobilePrefixes(host)
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }

    /// Wildcard host/path → regex body. A leading `*.` also matches the bare domain, so
    /// `*.reddit.com/r/*` matches both `reddit.com/r/x` and `old.reddit.com/r/x`.
    static func wildcardHostPathRegex(_ s: String) -> String {
        let normalized = normalizedPatternHostPath(s)
        if normalized.hasPrefix("*.") {
            return "(?:[^/]*\\.)?" + globToRegexBody(String(normalized.dropFirst(2)))
        }
        return globToRegexBody(normalized)
    }

    static func globToRegexBody(_ s: String) -> String {
        var re = ""
        for ch in s {
            if ch == "*" { re += ".*" } else { re += NSRegularExpression.escapedPattern(for: String(ch)) }
        }
        return re
    }
}

/// NSRegularExpression is immutable and thread-safe, but not marked Sendable.
struct NSRegularExpressionBox: @unchecked Sendable {
    let regex: NSRegularExpression
    let includeQuery: Bool
    init(_ regex: NSRegularExpression, includeQuery: Bool) {
        self.regex = regex
        self.includeQuery = includeQuery
    }
    func matches(_ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}
