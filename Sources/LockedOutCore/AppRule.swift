import Foundation

/// What part of an app a rule looks at.
public enum AppMatchField: String, Codable, Sendable, CaseIterable, Identifiable {
    case bundleID, name, path
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .bundleID: "Bundle ID"
        case .name: "App name"
        case .path: "Path"
        }
    }
}

public enum TextMatchMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case exact, contains, startsWith, regex
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .exact: "Is"
        case .contains: "Contains"
        case .startsWith: "Starts with"
        case .regex: "Matches regex"
        }
    }

    /// Case-insensitive comparison.
    public func matches(_ candidate: String, _ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        switch self {
        case .exact: return candidate.caseInsensitiveCompare(value) == .orderedSame
        case .contains: return candidate.range(of: value, options: .caseInsensitive) != nil
        case .startsWith: return candidate.range(of: value, options: [.caseInsensitive, .anchored]) != nil
        case .regex:
            guard let re = RegexCache.shared.regex(value) else { return false }
            return re.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)) != nil
        }
    }
}

/// Compiled app-rule regexes. Rules are checked against every running process, so compiling
/// a pattern each time would cost far more than the match itself.
final class RegexCache: @unchecked Sendable {
    static let shared = RegexCache()
    private let lock = NSLock()
    private var compiled: [String: NSRegularExpression?] = [:]

    func regex(_ pattern: String) -> NSRegularExpression? {
        lock.lock(); defer { lock.unlock() }
        if let hit = compiled[pattern] { return hit }
        let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        if compiled.count > 500 { compiled.removeAll() }
        compiled[pattern] = re
        return re
    }
}

public struct AppRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Name shown in the UI (e.g. "Messages").
    public var displayName: String
    public var field: AppMatchField
    public var mode: TextMatchMode
    public var value: String

    public init(id: UUID = UUID(), displayName: String, field: AppMatchField = .bundleID, mode: TextMatchMode = .exact,
                value: String) {
        self.id = id
        self.displayName = displayName
        self.field = field
        self.mode = mode
        self.value = value
    }

    /// Convenience for the common case of matching by bundle ID.
    public static func bundle(_ bundleID: String, name: String) -> AppRule {
        AppRule(displayName: name, field: .bundleID, mode: .exact, value: bundleID)
    }

    public func matches(_ app: AppIdentity) -> Bool {
        switch field {
        case .bundleID: return app.bundleID.map { mode.matches($0, value) } ?? false
        case .name: return mode.matches(app.name, value)
        case .path: return app.path.map { mode.matches($0, value) } ?? false
        }
    }
}

/// What LockedOut knows about a running app or process.
public struct AppIdentity: Hashable, Sendable {
    public var name: String
    public var bundleID: String?
    /// Path to the outermost .app bundle (or the executable if there is none).
    public var path: String?

    public init(name: String, bundleID: String?, path: String?) {
        self.name = name
        self.bundleID = bundleID
        self.path = path
    }
}

/// Guard rails: things LockedOut must never close or kill, whatever the user's rules say.
public enum ProcessSafety {
    /// Bundle IDs that are part of the system UI or LockedOut itself.
    public static let protectedBundleIDs: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver",
        "com.apple.controlcenter", "com.apple.notificationcenterui", "com.apple.Spotlight",
        "com.apple.SecurityAgent", "com.apple.coreservices.uiagent", "com.apple.UserNotificationCenter",
        "com.apple.WindowManager", "com.apple.WindowServer", "com.apple.wallpaper.agent",
        "com.apple.ScreenSaver.Engine", "com.apple.screensaver", "com.apple.VoiceOver",
        "com.apple.accessibility.AccessibilityVisualsAgent", "com.apple.AccessibilityUIServer",
        "com.apple.TextInputMenuAgent", "com.apple.TextInputSwitcher", "com.apple.PowerChime",
        "com.apple.CoreLocationAgent", "com.apple.backgroundtaskmanagement.agent",
        "com.apple.ScreenContinuity", "com.apple.universalcontrol",
        LockedOutIdentifiers.appBundleID,
    ]

    /// Path prefixes for system components that are never touched.
    public static let protectedPathPrefixes: [String] = [
        "/System/Library/", "/Library/Apple/", "/usr/", "/bin/", "/sbin/", "/System/iOSSupport/",
        "/System/Volumes/Preboot/Cryptexes/OS/", "/Library/Developer/CommandLineTools/",
    ]

    /// True if LockedOut must never close or kill this app/process.
    public static func isProtected(bundleID: String?, path: String?) -> Bool {
        if let bundleID {
            if protectedBundleIDs.contains(bundleID) { return true }
            if bundleID.hasPrefix(LockedOutIdentifiers.bundleIDPrefix) { return true }
        }
        if let path {
            if protectedPathPrefixes.contains(where: { path.hasPrefix($0) }) { return true }
        }
        return false
    }
}

/// Path helpers for mapping a process executable to its app bundle.
public enum AppBundlePath {
    /// `/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper`
    /// → `/Applications/Slack.app`. Nil if the path is not inside any .app bundle.
    public static func outermostApp(forExecutable path: String) -> String? {
        var result = ""
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            result += "/" + component
            if component.lowercased().hasSuffix(".app") { return result }
        }
        return nil
    }
}

/// Stable identifiers shared by the app, the daemon and the scripts.
public enum LockedOutIdentifiers {
    public static let bundleIDPrefix = "com.lockedout."
    public static let appBundleID = "com.lockedout.LockedOut"
    public static let daemonLabel = "com.lockedout.daemon"
    public static let daemonPlistName = "com.lockedout.daemon.plist"
}
