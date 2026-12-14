import XCTest
@testable import LockedOutCore

/// Fixed calendar and dates so tests don't depend on the machine's time zone.
enum T {
    static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        c.firstWeekday = 2
        return c
    }()
    /// 2026-12-07 is a Monday.
    static func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
}

final class PolicyEngineTests: XCTestCase {
    var messaging = Presets.messaging()
    var social = Blocklist(name: "Social", websites: [WebRule("reddit.com")], apps: [.bundle("com.hnc.Discord", name: "Discord")])

    func testNothingActive() {
        let config = LockedOutConfig(blocklists: [messaging])
        let p = PolicyEngine.evaluate(config: config, at: T.date(7, 10))
        XCTAssertFalse(p.isActive)
        XCTAssertNil(p.appBlock(for: AppIdentity(name: "Messages", bundleID: "com.apple.MobileSMS", path: "/System/Applications/Messages.app")))
    }

    func testSessionAndMethodPrecedence() {
        var killList = Blocklist(name: "Kill", apps: [.bundle("com.hnc.Discord", name: "Discord")], method: .kill)
        killList.includeBackgroundProcesses = false
        let s1 = FocusSession(name: "Quick", blocklistIDs: [social.id, killList.id], start: T.date(7, 9), end: T.date(7, 10))
        let p = PolicyEngine.evaluate(config: LockedOutConfig(blocklists: [social, killList], sessions: [s1]), at: T.date(7, 9, 30))
        XCTAssertEqual(p.appBlock(for: AppIdentity(name: "Discord", bundleID: "com.hnc.Discord", path: nil))?.method, .kill)
        XCTAssertFalse(PolicyEngine.evaluate(config: LockedOutConfig(blocklists: [social], sessions: [s1]), at: T.date(7, 10)).isActive)
    }

    func testNextTransition() {
        let session = FocusSession(name: "Quick", blocklistIDs: [messaging.id], start: T.date(7, 7), end: T.date(7, 8))
        let config = LockedOutConfig(blocklists: [messaging], sessions: [session])
        XCTAssertEqual(PolicyEngine.nextTransition(config: config, after: T.date(7, 6)), T.date(7, 7))
        XCTAssertEqual(PolicyEngine.nextTransition(config: config, after: T.date(7, 7, 30)), T.date(7, 8))
        XCTAssertNil(PolicyEngine.nextTransition(config: config, after: T.date(7, 8)))
    }

    func testMissingBlocklistIsIgnored() {
        let s = FocusSession(name: "Quick", blocklistIDs: [UUID()], start: T.date(7, 9), end: T.date(7, 10))
        XCTAssertFalse(PolicyEngine.evaluate(config: LockedOutConfig(sessions: [s]), at: T.date(7, 9, 30)).isActive)
    }
}

final class AppMatchingTests: XCTestCase {
    let slackHelper = AppIdentity(name: "Slack Helper", bundleID: "com.tinyspeck.slackmacgap", path: "/Applications/Slack.app")

    func testFieldsAndModes() {
        XCTAssertTrue(AppRule(displayName: "", field: .bundleID, mode: .exact, value: "COM.tinyspeck.slackmacgap").matches(slackHelper))
        XCTAssertTrue(AppRule(displayName: "", field: .name, mode: .contains, value: "slack").matches(slackHelper))
        XCTAssertTrue(AppRule(displayName: "", field: .name, mode: .startsWith, value: "Slack H").matches(slackHelper))
        XCTAssertFalse(AppRule(displayName: "", field: .name, mode: .exact, value: "Slack").matches(slackHelper))
        XCTAssertTrue(AppRule(displayName: "", field: .path, mode: .startsWith, value: "/Applications/Slack").matches(slackHelper))
        XCTAssertTrue(AppRule(displayName: "", field: .name, mode: .regex, value: "^slack h").matches(slackHelper))
        XCTAssertFalse(AppRule(displayName: "", field: .name, mode: .regex, value: "(").matches(slackHelper))
        XCTAssertFalse(AppRule(displayName: "", field: .name, mode: .contains, value: "").matches(slackHelper))
        let noTitle = AppIdentity(name: "X", bundleID: nil, path: nil)
        XCTAssertFalse(AppRule(displayName: "", field: .path, mode: .contains, value: "a").matches(noTitle))
        XCTAssertFalse(AppRule(displayName: "", field: .bundleID, mode: .contains, value: "a").matches(noTitle))
    }

    func testOutermostApp() {
        XCTAssertEqual(AppBundlePath.outermostApp(forExecutable: "/Applications/Slack.app/Contents/Frameworks/Slack Helper (Renderer).app/Contents/MacOS/Slack Helper (Renderer)"),
                       "/Applications/Slack.app")
        XCTAssertEqual(AppBundlePath.outermostApp(forExecutable: "/System/Applications/Messages.app/Contents/MacOS/Messages"),
                       "/System/Applications/Messages.app")
        XCTAssertNil(AppBundlePath.outermostApp(forExecutable: "/usr/libexec/imagent"))
        XCTAssertNil(AppBundlePath.outermostApp(forExecutable: "/System/Library/PrivateFrameworks/IMCore.framework/imagent.app".replacingOccurrences(of: ".app", with: "")))
    }

    func testSafetyNeverKillsSystemComponents() {
        XCTAssertTrue(ProcessSafety.isProtected(bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app"))
        XCTAssertTrue(ProcessSafety.isProtected(bundleID: nil, path: "/System/Library/PrivateFrameworks/IMCore.framework/imagent.app"))
        XCTAssertTrue(ProcessSafety.isProtected(bundleID: nil, path: "/usr/libexec/usernoted"))
        XCTAssertTrue(ProcessSafety.isProtected(bundleID: LockedOutIdentifiers.appBundleID, path: "/Applications/LockedOut.app"))
        XCTAssertFalse(ProcessSafety.isProtected(bundleID: "com.apple.MobileSMS", path: "/System/Applications/Messages.app"))
        XCTAssertFalse(ProcessSafety.isProtected(bundleID: "com.hnc.Discord", path: "/Applications/Discord.app"))

        // Even a rule that matches everything can't hit Finder.
        let everything = Blocklist(name: "All", apps: [AppRule(displayName: "All", field: .name, mode: .regex, value: ".*")])
        let s = FocusSession(name: "x", blocklistIDs: [everything.id], start: .distantPast, end: .distantFuture)
        let p = PolicyEngine.evaluate(config: LockedOutConfig(blocklists: [everything], sessions: [s]), at: Date())
        XCTAssertNil(p.appBlock(for: AppIdentity(name: "Finder", bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app")))
        XCTAssertNotNil(p.appBlock(for: AppIdentity(name: "Discord", bundleID: "com.hnc.Discord", path: "/Applications/Discord.app")))
    }

    func testMessagingPreset() {
        let m = Presets.messaging()
        let ids = Set(m.apps.map(\.value))
        for id in ["com.apple.MobileSMS", "com.apple.FaceTime", "com.hnc.Discord", "com.tinyspeck.slackmacgap",
                   "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop", "com.apple.mail"] {
            XCTAssertTrue(ids.contains(id), id)
        }
        XCTAssertTrue(m.websites.allSatisfy { $0.validationError == nil })
        for preset in Presets.urlPresets { XCTAssertTrue(preset.rules.allSatisfy { $0.validationError == nil }, preset.name) }
    }

    func testEntertainmentAndEverythingPresets() {
        let e = Presets.entertainment(), g = Presets.gaming(), all = Presets.everything(), m = Presets.messaging()
        let so = Presets.socialMedia(), sh = Presets.shopping()
        for list in [e, g, so, sh] {
            XCTAssertTrue((list.websites + list.exceptions).allSatisfy { $0.validationError == nil }, list.name)
        }
        XCTAssertTrue(Set(e.apps.map(\.value)).contains("com.valvesoftware.steam"))
        XCTAssertEqual(Set(all.apps.map(\.value)), Set((m.apps + e.apps + g.apps).map(\.value)))
        XCTAssertEqual(Set(all.websites.map(\.pattern)),
                       Set((m.websites + e.websites + g.websites + so.websites + sh.websites).map(\.pattern)))
        XCTAssertEqual(all.exceptions.map(\.pattern), sh.exceptions.map(\.pattern))
        XCTAssertEqual(all.apps.count, Set(all.apps.map(\.value)).count)
        XCTAssertEqual(all.websites.count, Set(all.websites.map(\.pattern)).count)
        XCTAssertEqual(LockedOutConfig.initial().blocklists.map(\.name), ["Messaging", "Entertainment", "Gaming", "Social Media", "Shopping", "Everything"])
    }

    func testOldConfigsGainTheNewLists() throws {
        func load(_ json: String) throws -> LockedOutConfig { try JSONDecoder().decode(LockedOutConfig.self, from: Data(json.utf8)) }
        func json(_ c: LockedOutConfig) throws -> String { String(decoding: try JSONEncoder().encode(c), as: UTF8.self) }
        var oldEverything = Presets.messaging()
        oldEverything.name = "Everything"
        var old = LockedOutConfig(blocklists: [Presets.messaging(), oldEverything])
        old.version = 1
        let a = try load(json(old)), b = try load(json(old))
        XCTAssertEqual(a.blocklists.map(\.name), ["Messaging", "Gaming", "Social Media", "Shopping", "Everything"])
        XCTAssertEqual(a.blocklists.map(\.id), b.blocklists.map(\.id))
        XCTAssertEqual(a.version, LockedOutConfig.currentVersion)
        let everything = a.blocklists.last!
        XCTAssertTrue(everything.websites.contains { $0.pattern == "discord.com" })
        XCTAssertTrue(everything.websites.contains { $0.pattern == "amazon.com" })
        XCTAssertTrue(everything.apps.contains { $0.value == "com.valvesoftware.steam" })
        XCTAssertEqual(everything.websites.count, Set(everything.websites.map(\.pattern)).count)

        // A version 2 config already has Gaming (or deleted it on purpose); only the version 3 lists are added.
        var v2 = LockedOutConfig(blocklists: [Presets.messaging()])
        v2.version = 2
        XCTAssertEqual(try load(json(v2)).blocklists.map(\.name), ["Messaging", "Social Media", "Shopping"])

        // Once migrated, deleting a list sticks.
        var current = a
        current.blocklists.remove(at: 1)
        XCTAssertEqual(try load(json(current)).blocklists.map(\.name), ["Messaging", "Social Media", "Shopping", "Everything"])
    }

    func testShoppingLeavesAWSAlone() {
        let g = PolicyGroup(source: ActiveSource(id: UUID(), kind: .session, name: "", until: nil, enforced: false),
                            blocklist: Presets.shopping())
        let matcher = WebPolicyMatcher(groups: [g])
        XCTAssertTrue(matcher.evaluate(url: "https://www.amazon.com/dp/B000").isBlocked)
        XCTAssertFalse(matcher.evaluate(url: "https://console.aws.amazon.com/ec2").isBlocked)
        XCTAssertFalse(matcher.evaluate(url: "https://aws.amazon.com/").isBlocked)
    }

    func testURLPresetsMatchTheirTargets() {
        func blocked(_ preset: String, _ url: String) -> Bool {
            let rules = Presets.urlPresets.first { $0.name.hasPrefix(preset) }!.rules
            let g = PolicyGroup(source: ActiveSource(id: UUID(), kind: .session, name: "", until: nil, enforced: false),
                                blocklist: Blocklist(name: preset, websites: rules))
            return WebPolicyMatcher(groups: [g]).evaluate(url: url).isBlocked
        }
        XCTAssertTrue(blocked("YouTube", "https://www.youtube.com/shorts/abc"))
        XCTAssertFalse(blocked("YouTube", "https://www.youtube.com/watch?v=abc"))
        XCTAssertTrue(blocked("Instagram", "https://www.instagram.com/reels/abc/"))
        XCTAssertTrue(blocked("Instagram", "https://www.instagram.com/reel/abc/"))
        XCTAssertFalse(blocked("Instagram", "https://www.instagram.com/someone/"))
        XCTAssertTrue(blocked("Reddit", "https://www.reddit.com/"))
        XCTAssertTrue(blocked("Reddit", "https://www.reddit.com/?feed=home"))
        XCTAssertTrue(blocked("Reddit", "https://www.reddit.com/r/all/"))
        XCTAssertFalse(blocked("Reddit", "https://www.reddit.com/r/swift/"))
        XCTAssertTrue(blocked("X", "https://x.com/home"))
        XCTAssertFalse(blocked("X", "https://x.com/someone/status/1"))
        XCTAssertTrue(blocked("TikTok", "https://www.tiktok.com/@x/video/1"))
    }
}

final class SingleBlockTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ start: Date, minutes: Double, enforced: Bool = false) -> FocusSession {
        FocusSession(name: "Messaging", blocklistIDs: [], start: start, end: start.addingTimeInterval(minutes * 60),
                     enforced: enforced)
    }

    func testStartingABlockReplacesTheRunningOne() {
        var c = LockedOutConfig()
        XCTAssertTrue(c.startSession(session(t0, minutes: 60), now: t0))
        let later = t0.addingTimeInterval(600)
        XCTAssertTrue(c.startSession(session(later, minutes: 60), now: later))
        let running = c.sessions.filter { $0.start <= later && later < $0.end }
        XCTAssertEqual(running.count, 1)
        XCTAssertEqual(running.first?.end, later.addingTimeInterval(3600))
    }

    func testCantReplaceALockedBlock() {
        var c = LockedOutConfig()
        c.startSession(session(t0, minutes: 60, enforced: true), now: t0)
        let later = t0.addingTimeInterval(600)
        XCTAssertFalse(c.startSession(session(later, minutes: 5), now: later))
        XCTAssertEqual(c.sessions.count, 1)
        XCTAssertEqual(c.sessions[0].end, t0.addingTimeInterval(3600))
    }

    func testCanStartAfterALockedBlockEnds() {
        var c = LockedOutConfig()
        c.startSession(session(t0, minutes: 10, enforced: true), now: t0)
        let after = t0.addingTimeInterval(700)
        XCTAssertTrue(c.startSession(session(after, minutes: 30), now: after))
    }
}
