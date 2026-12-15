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

    func testShowOnHomeDefaultsOnAndIsSaved() throws {
        // Lists saved before the setting existed have no showOnHome key.
        let old = try JSONDecoder().decode(Blocklist.self, from: Data(#"{"name":"Old"}"#.utf8))
        XCTAssertTrue(old.showOnHome)
        var hidden = Presets.shopping()
        hidden.showOnHome = false
        let back = try JSONDecoder().decode(Blocklist.self, from: try JSONEncoder().encode(hidden))
        XCTAssertFalse(back.showOnHome)
    }

    func testOneBlocklistStaysAndOneStaysOnHome() throws {
        var a = Presets.messaging(), b = Presets.gaming()
        b.showOnHome = false
        var config = LockedOutConfig(blocklists: [a, b])
        XCTAssertTrue(config.canDeleteBlocklist(a.id))
        XCTAssertFalse(config.canHideFromHome(a.id))   // the only one on Home
        XCTAssertTrue(config.canHideFromHome(b.id))
        XCTAssertFalse(LockedOutConfig(blocklists: [a]).canDeleteBlocklist(a.id))

        // Deleting the only list on Home puts another one there.
        config.blocklists.removeAll { $0.id == a.id }
        config.ensureOneOnHome()
        XCTAssertTrue(config.blocklists[0].showOnHome)

        // A saved file with every list hidden loads with the first one shown.
        a.showOnHome = false
        let hidden = LockedOutConfig(blocklists: [a, b])
        let loaded = try JSONDecoder().decode(LockedOutConfig.self, from: try JSONEncoder().encode(hidden))
        XCTAssertEqual(loaded.blocklists.map(\.showOnHome), [true, false])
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

    // MARK: Breaks

    private func videoBlock() -> (LockedOutConfig, FocusSession) {
        let list = Blocklist(name: "Video", websites: [WebRule("youtube.com")])
        var c = LockedOutConfig(blocklists: [list])
        let s = FocusSession(name: "Video", blocklistIDs: [list.id], start: t0, end: t0.addingTimeInterval(3 * 3600))
        c.startSession(s, now: t0)
        return (c, s)
    }

    func testIntentionalAccessDefaultsOffAndPersists() throws {
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(settings.intentionalAccess)
        settings.intentionalAccess = true
        let data = try JSONEncoder().encode(settings)
        XCTAssertTrue(try JSONDecoder().decode(AppSettings.self, from: data).intentionalAccess)
    }

    func testIntentionalAccessRejectsBlankInterruptionsWithoutChangingBlock() {
        var (c, s) = videoBlock()
        c.settings.intentionalAccess = true
        let original = c
        let at = t0.addingTimeInterval(60)
        for reason in ["", "  \t\n"] {
            XCTAssertFalse(c.startBreak(s.id, minutes: 5, now: at, reason: reason))
            XCTAssertFalse(c.endSession(s.id, now: at, reason: reason))
            XCTAssertEqual(c, original)
        }
        c.settings.intentionalAccess = false
        XCTAssertTrue(c.endSession(s.id, now: at))
    }

    func testRestartNeedsNoReasonWithIntentionalAccessEnabled() {
        var (c, original) = videoBlock()
        c.settings.intentionalAccess = true
        c.settings.saveReasons = true
        let at = t0.addingTimeInterval(60)
        let replacement = session(at, minutes: 30)
        XCTAssertTrue(c.startSession(replacement, now: at))
        XCTAssertEqual(c.sessions.first { $0.id == original.id }?.end, at)
        XCTAssertEqual(c.sessions.filter { $0.isRunning(at: at) }, [replacement])
    }

    func testIntentionalAccessValidReasonsAreTransient() throws {
        var (c, s) = videoBlock()
        c.settings.intentionalAccess = true
        let reason = "Answer a family call"
        XCTAssertTrue(c.startBreak(s.id, minutes: 5, now: t0, reason: reason))
        c.endBreak(s.id, now: t0.addingTimeInterval(10))
        let at = t0.addingTimeInterval(60)
        XCTAssertTrue(c.endSession(s.id, now: at, reason: reason))
        XCTAssertTrue(c.startSession(session(at, minutes: 30), now: at))
        XCTAssertTrue(c.startSession(session(at, minutes: 45), now: at))
        XCTAssertFalse(String(decoding: try JSONStore.encoder().encode(c), as: UTF8.self).contains(reason))
    }

    func testReasonDoesNotOverrideLockdown() {
        var c = LockedOutConfig()
        c.settings.intentionalAccess = true
        let locked = session(t0, minutes: 30, enforced: true)
        XCTAssertTrue(c.startSession(locked, now: t0))
        XCTAssertFalse(c.endSession(locked.id, now: t0, reason: "Lunch"))
        XCTAssertFalse(c.startBreak(locked.id, minutes: 5, now: t0, reason: "Lunch"))
        XCTAssertFalse(c.startSession(session(t0, minutes: 5), now: t0))
    }

    func testABreakStopsBlockingThenItResumes() {
        for minutes in AppSettings.breakLengthChoices {
            var (c, s) = videoBlock()
            let at = t0.addingTimeInterval(600)
            XCTAssertTrue(c.startBreak(s.id, minutes: minutes, now: at))
            let back = at.addingTimeInterval(TimeInterval(minutes * 60))
            XCTAssertFalse(PolicyEngine.evaluate(config: c, at: at).isActive)
            XCTAssertFalse(PolicyEngine.evaluate(config: c, at: back.addingTimeInterval(-1)).isActive)
            XCTAssertTrue(PolicyEngine.evaluate(config: c, at: back).isActive)
            // The block keeps its end time, and the app wakes up when the break ends.
            XCTAssertEqual(c.sessions[0].end, s.end)
            XCTAssertEqual(PolicyEngine.nextTransition(config: c, after: at), back)
        }
    }

    func testBreaksOnlyAfterTheTimeBetweenThem() {
        for interval in AppSettings.breakIntervalChoices {
            var (c, s) = videoBlock()
            c.settings.breakIntervalMinutes = interval
            XCTAssertTrue(c.startBreak(s.id, minutes: 5, now: t0))
            let breakOver = t0.addingTimeInterval(300)
            // Not during the break, and not until `interval` minutes after it ends.
            XCTAssertFalse(c.canTakeBreak(s.id, at: t0.addingTimeInterval(60)))
            XCTAssertFalse(c.startBreak(s.id, minutes: 1, now: breakOver.addingTimeInterval(TimeInterval(interval * 60) - 1)))
            XCTAssertEqual(c.nextBreakAllowed(at: breakOver), breakOver.addingTimeInterval(TimeInterval(interval * 60)))
            XCTAssertTrue(c.startBreak(s.id, minutes: 1, now: breakOver.addingTimeInterval(TimeInterval(interval * 60))))
        }
    }

    func testEndingABreakEarlyResumesNow() {
        var (c, s) = videoBlock()
        XCTAssertTrue(c.startBreak(s.id, minutes: 10, now: t0))
        let early = t0.addingTimeInterval(120)
        c.endBreak(s.id, now: early)
        XCTAssertTrue(PolicyEngine.evaluate(config: c, at: early).isActive)
        // The wait for the next break counts from when blocking started again.
        XCTAssertEqual(c.nextBreakAllowed(at: early), early.addingTimeInterval(30 * 60))
    }

    func testRestartingDoesntGiveAnotherBreak() {
        var (c, s) = videoBlock()
        XCTAssertTrue(c.startBreak(s.id, minutes: 1, now: t0))
        let later = t0.addingTimeInterval(120)
        let again = FocusSession(name: "Video", blocklistIDs: s.blocklistIDs, start: later, end: later.addingTimeInterval(3600))
        c.startSession(again, now: later)
        XCTAssertFalse(c.canTakeBreak(again.id, at: later))
    }

    func testNoBreaksForLockedBlocksLimitsOrOnlyOddLengths() {
        var c = LockedOutConfig(blocklists: [Blocklist(name: "Games", websites: [WebRule("poki.com")])])
        let locked = FocusSession(name: "Games", blocklistIDs: [c.blocklists[0].id], start: t0, end: t0.addingTimeInterval(3600),
                                  enforced: true)
        c.startSession(locked, now: t0)
        XCTAssertFalse(c.startBreak(locked.id, minutes: 5, now: t0))
        c.startDailyLimit(for: c.blocklists[0].id, now: t0)
        XCTAssertFalse(c.startBreak(c.sessions[1].id, minutes: 5, now: t0))
        var (v, s) = videoBlock()
        XCTAssertFalse(v.startBreak(s.id, minutes: 30, now: t0))
        XCTAssertNil(v.lastBreakEnd)
    }

    func testABreakNearTheEndStopsAtTheEnd() {
        var (c, s) = videoBlock()
        let nearEnd = s.end.addingTimeInterval(-60)
        XCTAssertTrue(c.startBreak(s.id, minutes: 10, now: nearEnd))
        XCTAssertEqual(c.sessions[0].breakEnd, s.end)
    }

    // MARK: Daily limits

    func testDailyLimitUsesTitleAndRespectsExceptions() {
        let list = Blocklist(name: "News", exceptions: [WebRule("example.org/work")],
                             keywords: ["sports"], dailyLimitMinutes: 15)
        let matcher = DailyLimitMatcher(blocklists: [list])
        let app = AppIdentity(name: "Safari", bundleID: "com.apple.Safari", path: nil)
        XCTAssertEqual(matcher.lists(app: app, url: "https://example.org", title: "Sports news"), [list])
        XCTAssertTrue(matcher.lists(app: app, url: "https://example.org/work", title: "Sports news").isEmpty)
    }

    func testOutOfRangeDailyLimit() throws {
        let data = Data(#"{"dailyLimitMinutes":9223372036854775807}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Blocklist.self, from: data).dailyLimitMinutes, 1440)
    }

    func testDailyLimitBlocksUntilMidnight() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let list = Blocklist(name: "Video", websites: [WebRule("youtube.com")], dailyLimitMinutes: 30)
        var c = LockedOutConfig(blocklists: [list])
        let now = t0
        XCTAssertTrue(c.startDailyLimit(for: list.id, now: now, calendar: cal))
        XCTAssertFalse(c.startDailyLimit(for: list.id, now: now.addingTimeInterval(60), calendar: cal))
        let limit = c.dailyLimitSession(for: list.id, at: now)!
        XCTAssertEqual(limit.end, cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)))
        XCTAssertTrue(PolicyEngine.evaluate(config: c, at: now).groups.contains { $0.blocklistID == list.id })
        // Starting a block by hand doesn't end the limit.
        let other = Blocklist(name: "Other")
        c.blocklists.append(other)
        c.startSession(FocusSession(name: "Other", blocklistIDs: [other.id], start: now, end: now.addingTimeInterval(60)), now: now)
        XCTAssertNotNil(c.dailyLimitSession(for: list.id, at: now))
    }

    func testLimitUsageStartsOverEachDay() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let id = UUID()
        var usage = DailyLimitUsage()
        usage.add(120, to: id, at: t0, calendar: cal)
        usage.add(30, to: id, at: t0.addingTimeInterval(5), calendar: cal)
        XCTAssertEqual(usage.used(id, at: t0, calendar: cal), 150)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: t0)!
        XCTAssertEqual(usage.used(id, at: tomorrow, calendar: cal), 0)
        usage.add(5, to: id, at: tomorrow, calendar: cal)
        XCTAssertEqual(usage.used(id, at: tomorrow, calendar: cal), 5)
        let data = try! JSONEncoder().encode(usage)
        XCTAssertEqual(try! JSONDecoder().decode(DailyLimitUsage.self, from: data), usage)
    }

    func testLimitMatcherCountsAppsAndSites() {
        let list = Blocklist(name: "Fun", websites: [WebRule("youtube.com")], exceptions: [WebRule("youtube.com/feed/library")],
                             apps: [.bundle("com.valvesoftware.steam", name: "Steam")], dailyLimitMinutes: 15)
        let unlimited = Blocklist(name: "Work", websites: [WebRule("github.com")])
        let m = DailyLimitMatcher(blocklists: [list, unlimited])
        XCTAssertEqual(m.entries.count, 1)
        XCTAssertTrue(m.needsPages)
        let safari = AppIdentity(name: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app")
        XCTAssertEqual(m.lists(app: safari, url: "https://www.youtube.com/watch?v=1").map(\.id), [list.id])
        XCTAssertTrue(m.lists(app: safari, url: "https://youtube.com/feed/library").isEmpty)
        XCTAssertTrue(m.lists(app: safari, url: "https://github.com").isEmpty)
        let steam = AppIdentity(name: "Steam", bundleID: "com.valvesoftware.steam", path: "/Applications/Steam.app")
        XCTAssertEqual(m.lists(app: steam, url: nil).map(\.id), [list.id])
    }

    func testOldConfigsDecodeWithoutTheNewFields() throws {
        let json = """
        {"version":3,"blocklists":[{"id":"\(UUID().uuidString)","name":"A"}],
         "sessions":[{"id":"\(UUID().uuidString)","name":"A","blocklistIDs":[],"start":0,"end":60,"enforced":false}],
         "settings":{"showHUD":true}}
        """
        let c = try JSONDecoder().decode(LockedOutConfig.self, from: Data(json.utf8))
        XCTAssertNil(c.blocklists[0].dailyLimitMinutes)
        XCTAssertFalse(c.sessions[0].isDailyLimit)
        XCTAssertNil(c.sessions[0].breakEnd)
        XCTAssertNil(c.lastBreakEnd)
        XCTAssertEqual(c.settings.breakIntervalMinutes, 30)
        // And round-trip with them.
        var d = c
        d.blocklists[0].dailyLimitMinutes = 45
        d.settings.breakIntervalMinutes = 45
        let back = try JSONDecoder().decode(LockedOutConfig.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.blocklists[0].dailyLimitMinutes, 45)
        XCTAssertEqual(back.settings.breakIntervalMinutes, 45)
    }
}
