import Foundation

/// How LockedOut can read a browser's tabs.
public enum BrowserFamily: String, Sendable, Codable {
    /// Safari's AppleScript dictionary (`current tab`, `name`).
    case safari
    /// Chrome's AppleScript dictionary (`active tab`, `title`), shared by Chromium browsers.
    case chromium
    /// No usable AppleScript (Firefox and its forks): LockedOut can't see what's open.
    case unreadable
}

public struct BrowserInfo: Hashable, Sendable {
    public var bundleID: String
    public var name: String
    public var family: BrowserFamily
}

public enum BrowserCatalog {
    public static let all: [BrowserInfo] = {
        let safari: [(String, String)] = [
            ("com.apple.Safari", "Safari"),
            ("com.apple.SafariTechnologyPreview", "Safari Technology Preview"),
            ("com.kagi.kagimacOS", "Orion"),
        ]
        let chromium: [(String, String)] = [
            ("com.google.Chrome", "Google Chrome"), ("com.google.Chrome.beta", "Chrome Beta"),
            ("com.google.Chrome.dev", "Chrome Dev"), ("com.google.Chrome.canary", "Chrome Canary"),
            ("org.chromium.Chromium", "Chromium"),
            ("com.brave.Browser", "Brave"), ("com.brave.Browser.beta", "Brave Beta"), ("com.brave.Browser.nightly", "Brave Nightly"),
            ("com.microsoft.edgemac", "Microsoft Edge"), ("com.microsoft.edgemac.Beta", "Edge Beta"),
            ("com.microsoft.edgemac.Dev", "Edge Dev"), ("com.microsoft.edgemac.Canary", "Edge Canary"),
            ("com.vivaldi.Vivaldi", "Vivaldi"),
            ("company.thebrowser.Browser", "Arc"), ("company.thebrowser.dia", "Dia"),
            ("com.operasoftware.Opera", "Opera"), ("com.operasoftware.OperaGX", "Opera GX"),
        ]
        let unreadable: [(String, String)] = [
            ("org.mozilla.firefox", "Firefox"), ("org.mozilla.firefoxdeveloperedition", "Firefox Developer Edition"),
            ("org.mozilla.nightly", "Firefox Nightly"), ("app.zen-browser.zen", "Zen"),
            ("org.torproject.torbrowser", "Tor Browser"), ("net.mullvad.mullvadbrowser", "Mullvad Browser"),
            ("io.gitlab.librewolf-community", "LibreWolf"), ("net.waterfox.waterfox", "Waterfox"),
            ("one.ablaze.floorp", "Floorp"), ("com.duckduckgo.macos.browser", "DuckDuckGo"),
        ]
        return safari.map { BrowserInfo(bundleID: $0.0, name: $0.1, family: .safari) }
            + chromium.map { BrowserInfo(bundleID: $0.0, name: $0.1, family: .chromium) }
            + unreadable.map { BrowserInfo(bundleID: $0.0, name: $0.1, family: .unreadable) }
    }()

    private static let byID: [String: BrowserInfo] = Dictionary(all.map { ($0.bundleID.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })

    public static func info(bundleID: String?) -> BrowserInfo? {
        guard let bundleID else { return nil }
        return byID[bundleID.lowercased()]
    }
}

/// AppleScript sources for reading and redirecting tabs. Every script checks the browser is
/// already running first (it never launches one) and is wrapped in a timeout.
public enum BrowserScripts {
    /// Quotes a string as an AppleScript literal.
    public static func literal(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n", "\r", "\t": out += " "
            default:
                if ch.value < 0x20 { continue }
                out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }

    private static func wrap(_ bundleID: String, timeout: Int, _ body: String) -> String {
        let id = literal(bundleID)
        return """
        if application id \(id) is running then
            with timeout of \(timeout) seconds
                tell application id \(id)
        \(body)
                end tell
            end timeout
        end if
        return {}
        """
    }

    /// Returns `{url, title}` of the frontmost window's visible tab, or `{}`.
    public static func frontTab(_ b: BrowserInfo) -> String? {
        switch b.family {
        case .safari:
            wrap(b.bundleID, timeout: 2, """
                    if (count of windows) is 0 then return {}
                    tell current tab of front window to return {URL, name}
            """)
        case .chromium:
            wrap(b.bundleID, timeout: 2, """
                    if (count of windows) is 0 then return {}
                    tell active tab of front window to return {URL, title}
            """)
        case .unreadable: nil
        }
    }

    /// Returns `{urls, titles}`: per window, a list of each tab's URL and title.
    public static func allTabs(_ b: BrowserInfo) -> String? {
        switch b.family {
        case .safari:
            wrap(b.bundleID, timeout: 4, """
                    set ws to every window whose visible is true
                    set u to {}
                    set t to {}
                    repeat with w in ws
                        try
                            set wu to URL of every tab of w
                            set wt to name of every tab of w
                        on error
                            set wu to {}
                            set wt to {}
                        end try
                        set end of u to wu
                        set end of t to wt
                    end repeat
                    return {u, t}
            """)
        case .chromium:
            // Window by window: some windows (Arc's Little Arc, for one) can't list their tabs.
            // A failing window still gets an empty entry so tab positions stay aligned.
            wrap(b.bundleID, timeout: 4, """
                    set u to {}
                    set t to {}
                    repeat with i from 1 to (count of windows)
                        try
                            set wu to URL of every tab of window i
                            set wt to title of every tab of window i
                        on error
                            set wu to {}
                            set wt to {}
                        end try
                        set end of u to wu
                        set end of t to wt
                    end repeat
                    return {u, t}
            """)
        case .unreadable: nil
        }
    }

    /// Where a blocked tab is.
    public enum Target: Sendable, Hashable {
        case front
        /// 1-based window and tab index, as returned by `allTabs` (visible windows for Safari).
        case tab(window: Int, tab: Int)
    }

    /// Sends the tab to `destination`, only if it still shows `expectedURL`.
    public static func redirect(_ b: BrowserInfo, target: Target, expectedURL: String, destination: String) -> String? {
        let tabRef: String
        switch (b.family, target) {
        case (.safari, .front): tabRef = "current tab of front window"
        case (.chromium, .front): tabRef = "active tab of front window"
        case (.safari, .tab(let w, let t)): tabRef = "tab \(t) of (item \(w) of (every window whose visible is true))"
        case (.chromium, .tab(let w, let t)): tabRef = "tab \(t) of window \(w)"
        case (.unreadable, _): return nil
        }
        return wrap(b.bundleID, timeout: 3, """
                set theTab to \(tabRef)
                if (URL of theTab as text) is \(literal(expectedURL)) then
                    set URL of theTab to \(literal(destination))
                    return {true}
                end if
                return {false}
        """)
    }
}

public enum WebEnforcement {
    /// True if some active website rule can only be enforced by reading the page in the browser,
    /// not by LockedOut's /etc/hosts section: paths, wildcards, queries, regexes, keywords
    /// and sites with exceptions. Browsers LockedOut can't read only need to be
    /// closed when this is true.
    public static func needsPageInspection(_ policy: ActivePolicy) -> Bool {
        let covered = HostsFile.domains(for: policy)
        for g in policy.groups {
            if !g.keywords.isEmpty { return true }
            for rule in g.webRules {
                guard let domain = rule.wholeSiteDomain, covered.contains(domain) else { return true }
            }
        }
        return false
    }
}
