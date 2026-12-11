import Foundation

public enum Presets {
    /// Messaging apps (and their web versions).
    public static let messagingApps: [(bundleID: String, name: String)] = [
        ("com.apple.MobileSMS", "Messages"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.hnc.Discord", "Discord"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("net.whatsapp.WhatsApp", "WhatsApp"),
        ("desktop.WhatsApp", "WhatsApp (Legacy)"),
        ("ru.keepcoder.Telegram", "Telegram"),
        ("org.telegram.desktop", "Telegram Desktop"),
        ("org.whispersystems.signal-desktop", "Signal"),
        ("com.apple.mail", "Mail"),
    ]

    public static let messagingSites = ["discord.com", "web.whatsapp.com", "web.telegram.org", "app.slack.com", "messenger.com"]

    public static func messaging(id: UUID = UUID()) -> Blocklist {
        Blocklist(
            id: id,
            name: "Messaging",
            symbol: "message",
            websites: messagingSites.map { WebRule($0) },
            apps: messagingApps.map { AppRule.bundle($0.bundleID, name: $0.name) },
            method: .close,
            includeBackgroundProcesses: true
        )
    }

    /// Games, video and social feeds. Music apps are left out on purpose: plenty of people focus to music.
    public static let entertainmentApps: [(bundleID: String, name: String)] = [
        ("com.valvesoftware.steam", "Steam"),
        ("com.epicgames.EpicGamesLauncher", "Epic Games Launcher"),
        ("com.roblox.RobloxPlayer", "Roblox"),
        ("com.mojang.minecraftlauncher", "Minecraft"),
        ("com.apple.TV", "TV"),
        ("com.amazon.aiv.AIVApp", "Prime Video"),
    ]

    public static let entertainmentSites = [
        "youtube.com", "netflix.com", "twitch.tv", "tiktok.com", "instagram.com", "facebook.com",
        "x.com", "twitter.com", "reddit.com", "hulu.com", "disneyplus.com", "primevideo.com",
        "max.com", "crunchyroll.com", "roblox.com", "9gag.com",
    ]

    public static func entertainment(id: UUID = UUID()) -> Blocklist {
        Blocklist(
            id: id,
            name: "Entertainment",
            symbol: "tv",
            websites: entertainmentSites.map { WebRule($0) },
            apps: entertainmentApps.map { AppRule.bundle($0.bundleID, name: $0.name) },
            method: .close,
            includeBackgroundProcesses: true
        )
    }

    /// Messaging and Entertainment together.
    public static func everything(id: UUID = UUID()) -> Blocklist {
        Blocklist(
            id: id,
            name: "Everything",
            symbol: "nosign",
            websites: (messagingSites + entertainmentSites).map { WebRule($0) },
            apps: (messagingApps + entertainmentApps).map { AppRule.bundle($0.bundleID, name: $0.name) },
            method: .close,
            includeBackgroundProcesses: true
        )
    }

    /// The built-in lists, in menu order.
    public static let builtIn: [(name: String, make: @Sendable () -> Blocklist)] = [
        ("Messaging", { messaging() }), ("Entertainment", { entertainment() }), ("Everything", { everything() }),
    ]

    public struct URLPreset: Identifiable, Hashable, Sendable {
        public var id: String { name }
        public var name: String
        public var symbol: String
        public var rules: [WebRule]
    }

    /// One-click presets for the most common feeds.
    public static let urlPresets: [URLPreset] = [
        URLPreset(name: "YouTube Shorts", symbol: "play.rectangle", rules: [WebRule("youtube.com/shorts")]),
        URLPreset(name: "Instagram Reels", symbol: "camera", rules: [WebRule("instagram.com/reels"), WebRule("instagram.com/reel")]),
        URLPreset(name: "Facebook Reels", symbol: "film", rules: [WebRule("facebook.com/reel"), WebRule("facebook.com/reels")]),
        URLPreset(name: "Reddit Front Page and r/all", symbol: "list.bullet.rectangle", rules: [
            WebRule("https://reddit.com/"), WebRule("reddit.com/r/all"), WebRule("reddit.com/r/popular"),
            WebRule("reddit.com/best"), WebRule("reddit.com/hot"), WebRule("reddit.com/new"),
        ]),
        URLPreset(name: "X “For You” Feed", symbol: "text.bubble", rules: [WebRule("x.com/home"), WebRule("twitter.com/home")]),
        URLPreset(name: "TikTok", symbol: "music.note", rules: [WebRule("tiktok.com")]),
    ]
}

/// Plain-text import/export of rules, one per line:
///
///     # comments and blank lines are ignored
///     reddit.com                       ← website rule (type detected)
///     allow: reddit.com/r/learnprogramming
///     keyword: shorts
///     app: com.hnc.Discord
///     regex: ^youtube\.com/watch\?.*list=
public enum RuleListText {
    public struct Parsed: Hashable, Sendable {
        public var websites: [WebRule] = []
        public var exceptions: [WebRule] = []
        public var keywords: [String] = []
        public var apps: [AppRule] = []
        /// Line numbers (1-based) that couldn't be understood, with the reason.
        public var problems: [(line: Int, message: String)] = []

        public static func == (a: Parsed, b: Parsed) -> Bool {
            a.websites == b.websites && a.exceptions == b.exceptions && a.keywords == b.keywords && a.apps == b.apps
                && a.problems.map(\.line) == b.problems.map(\.line)
        }
        public func hash(into h: inout Hasher) { h.combine(websites); h.combine(exceptions); h.combine(keywords); h.combine(apps) }
    }

    public static func parse(_ text: String) -> Parsed {
        var p = Parsed()
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let lower = line.lowercased()
            func value(after prefix: String) -> String { String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) }

            if lower.hasPrefix("allow:") {
                let rule = WebRule(value(after: "allow:"))
                if let e = rule.validationError { p.problems.append((index + 1, e)) } else { p.exceptions.append(rule) }
            } else if lower.hasPrefix("keyword:") {
                let k = value(after: "keyword:")
                if k.count >= 2 { p.keywords.append(k) } else { p.problems.append((index + 1, "Keywords need at least 2 characters.")) }
            } else if lower.hasPrefix("app:") {
                let id = value(after: "app:")
                if id.isEmpty { p.problems.append((index + 1, "Missing bundle ID.")) } else { p.apps.append(.bundle(id, name: id)) }
            } else {
                let rule = WebRule(line)
                if let e = rule.validationError { p.problems.append((index + 1, e)) } else { p.websites.append(rule) }
            }
        }
        return p
    }

    public static func export(_ list: Blocklist) -> String {
        var lines = ["# LockedOut blocklist: \(list.name)"]
        lines += list.websites.map { $0.kind == .regex ? "regex: \($0.pattern)" : $0.pattern }
        lines += list.exceptions.map { "allow: " + ($0.kind == .regex ? "regex: \($0.pattern)" : $0.pattern) }
        lines += list.keywords.map { "keyword: \($0)" }
        lines += list.apps.filter { $0.field == .bundleID && $0.mode == .exact }.map { "app: \($0.value)" }
        return lines.joined(separator: "\n") + "\n"
    }
}
