import Foundation

/// Pure logic for LockedOut's section of /etc/hosts. The daemon does the I/O.
public enum HostsFile {
    public static let beginMarker = "# LockedOut BEGIN"
    public static let endMarker = "# LockedOut END"
    static let note = "# Managed by LockedOut. Removed automatically when blocking ends."

    /// Domains that are never written to /etc/hosts because the system or iCloud depends on
    /// them. They can still be blocked in the browser.
    public static let neverBlockDomains: Set<String> = [
        "apple.com", "icloud.com", "icloud-content.com", "apple-cloudkit.com", "mzstatic.com",
        "cdn-apple.com", "apple.news", "push.apple.com", "itunes.com", "aaplimg.com", "localhost",
    ]

    /// The domains whole-site rules should block through /etc/hosts. A domain is skipped if
    /// an exception in the same group lives under it (hosts can't allow just one page) or if
    /// it is a system domain.
    public static func domains(for policy: ActivePolicy) -> Set<String> {
        var result = Set<String>()
        for group in policy.groups {
            let exceptionHosts = group.exceptions.compactMap { NormalizedURL($0.kind == .regex ? "" : CompiledWebRule.splitPattern($0.pattern).0)?.host }
            for rule in group.webRules {
                guard let domain = rule.wholeSiteDomain, isHostsSafe(domain) else { continue }
                if exceptionHosts.contains(where: { CompiledWebRule.hostMatchesDomain($0, domain) || CompiledWebRule.hostMatchesDomain(domain, $0) }) {
                    continue
                }
                // Regex exceptions could match anything on the site; be conservative.
                if group.exceptions.contains(where: { $0.kind == .regex }) { continue }
                for variant in [domain, "www." + domain, "m." + domain, "mobile." + domain] { result.insert(variant) }
            }
        }
        return result
    }

    static func isHostsSafe(_ domain: String) -> Bool {
        guard domain.contains("."), !domain.hasPrefix("["),
              domain.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return false }
        // Skip IP literals.
        if domain.split(separator: ".").allSatisfy({ $0.allSatisfy(\.isNumber) }) { return false }
        return !neverBlockDomains.contains { domain == $0 || domain.hasSuffix("." + $0) }
    }

    /// The domains currently listed in LockedOut's section of `contents`.
    public static func currentDomains(in contents: String) -> Set<String> {
        var domains = Set<String>()
        var inside = false
        for line in contents.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t == beginMarker { inside = true; continue }
            if t == endMarker { inside = false; continue }
            if inside, let d = parseEntry(t) { domains.insert(d) }
        }
        return domains
    }

    /// Returns `contents` with LockedOut's section replaced by one for `domains` (or removed
    /// when `domains` is empty). Everything outside the markers is kept byte-for-byte.
    /// Repairs damage: duplicate sections are merged away, and a BEGIN with no END only
    /// swallows lines that look like LockedOut entries.
    public static func apply(domains: Set<String>, to contents: String) -> String {
        let lines = contents.components(separatedBy: "\n")
        var kept: [String] = []
        var i = 0
        while i < lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t == beginMarker {
                // Find a matching END.
                if let end = lines[(i + 1)...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == endMarker }),
                   lines[(i + 1)..<end].allSatisfy({ isOwnLine($0) }) {
                    i = end + 1
                    continue
                }
                // Unterminated (or contains foreign lines): drop the marker and only our own entries.
                i += 1
                while i < lines.count, isOwnLine(lines[i]), lines[i].trimmingCharacters(in: .whitespaces) != beginMarker {
                    i += 1
                }
                continue
            }
            if t == endMarker { i += 1; continue }   // stray END
            kept.append(lines[i])
            i += 1
        }

        // Drop trailing blank lines we may have left behind, keeping a single final newline.
        while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeLast() }
        var out = kept.joined(separator: "\n")
        if !domains.isEmpty {
            if !out.isEmpty { out += "\n\n" }
            out += section(for: domains)
        }
        if !out.isEmpty && !out.hasSuffix("\n") { out += "\n" }
        return out
    }

    public static func section(for domains: Set<String>) -> String {
        var lines = [beginMarker, note]
        for d in domains.sorted() {
            lines.append("0.0.0.0 \(d)")
            lines.append(":: \(d)")
        }
        lines.append(endMarker)
        return lines.joined(separator: "\n")
    }

    static func parseEntry(_ line: String) -> String? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count == 2, parts[0] == "0.0.0.0" || parts[0] == "::" else { return nil }
        return String(parts[1])
    }

    static func isOwnLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t == note || t.isEmpty || parseEntry(t) != nil
    }
}
