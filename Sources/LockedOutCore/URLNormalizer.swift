import Foundation

/// A URL reduced to the parts LockedOut matches against.
///
/// Normalization rules (applied to both tab URLs and rule patterns):
/// - scheme is lowercased; `http` and `https` are treated the same
/// - host is lowercased, port/userinfo/trailing dot removed, and one or more
///   leading `www.`, `m.`, `mobile.` labels are stripped
/// - path and query are percent-decoded and lowercased; `+` in the query is a space
/// - trailing slashes are removed from the path (the root path is `""`)
/// - the fragment (`#…`) is ignored
public struct NormalizedURL: Hashable, Sendable, CustomStringConvertible {
    public let scheme: String
    public let host: String
    public let path: String
    public let query: String

    /// `true` for http/https (and scheme-less input). Other schemes (about:, chrome://,
    /// file://, the block page) are never blocked.
    public var isWeb: Bool { scheme == "http" || scheme == "https" }

    /// `host` + `path`, e.g. `youtube.com/shorts/abc`.
    public var hostAndPath: String { host + path }

    /// `host` + `path` + `?query` (if any). This is what wildcard, query and regex rules see.
    public var matchString: String { query.isEmpty ? hostAndPath : hostAndPath + "?" + query }

    public var description: String { matchString }

    /// Query parameters as decoded (name, value) pairs, in order.
    public var queryItems: [(name: String, value: String)] {
        Self.parseQuery(query)
    }

    public init?(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        // Drop fragment.
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }

        // Scheme.
        var scheme = "http"
        if let range = s.range(of: "://") {
            let candidate = s[..<range.lowerBound]
            if !candidate.isEmpty, candidate.allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }) {
                scheme = candidate.lowercased()
                s = String(s[range.upperBound...])
            }
        } else if s.hasPrefix("//") {
            s.removeFirst(2)
        } else if let colon = s.firstIndex(of: ":"),
                  ["about", "data", "javascript", "blob", "mailto"].contains(s[..<colon].lowercased()) {
            // Opaque non-web URLs such as about:blank.
            self.scheme = s[..<colon].lowercased()
            self.host = ""
            self.path = String(s[s.index(after: colon)...]).lowercased()
            self.query = ""
            return
        }

        // Authority ends at the first "/" or "?".
        let authorityEnd = s.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? s.endIndex
        var authority = String(s[..<authorityEnd])
        var rest = String(s[authorityEnd...])

        if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
        if authority.hasPrefix("[") {
            // IPv6 literal: keep the bracketed part, drop any port.
            if let close = authority.firstIndex(of: "]") { authority = String(authority[...close]) }
        } else if let colon = authority.lastIndex(of: ":"),
                  authority[authority.index(after: colon)...].allSatisfy(\.isNumber) {
            authority = String(authority[..<colon])
        }
        var host = authority.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        host = Self.stripMobilePrefixes(host)

        // Path and query.
        var rawPath = rest
        var rawQuery = ""
        if let q = rest.firstIndex(of: "?") {
            rawPath = String(rest[..<q])
            rawQuery = String(rest[rest.index(after: q)...])
        }
        rest = ""
        var path = Self.decode(rawPath).lowercased()
        while path.hasSuffix("/") { path.removeLast() }
        if !path.isEmpty && !path.hasPrefix("/") { path = "/" + path }

        let query = Self.decode(rawQuery.replacingOccurrences(of: "+", with: " ")).lowercased()

        guard !host.isEmpty || scheme == "file" else { return nil }
        self.scheme = scheme
        self.host = host
        self.path = path
        self.query = query
    }

    /// Strips `www.`, `m.` and `mobile.` labels from the front of a host, but never
    /// down to a bare TLD (`m.com` stays `m.com`).
    public static func stripMobilePrefixes(_ host: String) -> String {
        var h = host
        var changed = true
        while changed {
            changed = false
            for prefix in ["www.", "m.", "mobile."] where h.hasPrefix(prefix) {
                let remainder = String(h.dropFirst(prefix.count))
                if remainder.contains(".") {
                    h = remainder
                    changed = true
                }
            }
        }
        return h
    }

    /// Percent-decodes repeatedly (handles double-encoding) but stops if decoding fails.
    static func decode(_ s: String) -> String {
        var current = s
        for _ in 0..<3 {
            guard current.contains("%"), let decoded = current.removingPercentEncoding, decoded != current else { break }
            current = decoded
        }
        return current
    }

    static func parseQuery(_ query: String) -> [(name: String, value: String)] {
        guard !query.isEmpty else { return [] }
        return query.split(separator: "&", omittingEmptySubsequences: true).map { pair in
            if let eq = pair.firstIndex(of: "=") {
                return (String(pair[..<eq]), String(pair[pair.index(after: eq)...]))
            }
            return (String(pair), "")
        }
    }
}

/// Glob matching where `*` matches any run of characters (including `/`, `?` and `&`).
/// Matching is anchored and case-insensitive.
public struct Glob: Sendable {
    public let pattern: String
    private let regex: NSRegularExpression?

    public init(_ pattern: String) {
        self.pattern = pattern
        var re = "^"
        for ch in pattern {
            if ch == "*" { re += ".*" } else { re += NSRegularExpression.escapedPattern(for: String(ch)) }
        }
        re += "$"
        self.regex = try? NSRegularExpression(pattern: re, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    public func matches(_ s: String) -> Bool {
        guard let regex else { return false }
        return regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}
