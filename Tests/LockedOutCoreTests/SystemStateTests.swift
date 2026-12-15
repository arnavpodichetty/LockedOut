import XCTest
@testable import LockedOutCore

final class HostsFileTests: XCTestCase {
    let original = """
    ##
    # Host Database
    ##
    127.0.0.1\tlocalhost
    255.255.255.255\tbroadcasthost
    ::1             localhost
    10.0.0.5 nas.local

    """

    func testAddAndRemoveRoundTripsExactly() {
        let added = HostsFile.apply(domains: ["reddit.com", "www.reddit.com"], to: original)
        XCTAssertTrue(added.hasPrefix(original.trimmingCharacters(in: .newlines)))
        XCTAssertTrue(added.contains("# LockedOut BEGIN\n"))
        XCTAssertTrue(added.contains("0.0.0.0 reddit.com\n:: reddit.com\n"))
        XCTAssertTrue(added.hasSuffix("# LockedOut END\n"))
        XCTAssertEqual(HostsFile.currentDomains(in: added), ["reddit.com", "www.reddit.com"])
        XCTAssertEqual(HostsFile.apply(domains: [], to: added), original)
    }

    func testIdempotentAndNoDuplicates() {
        let once = HostsFile.apply(domains: ["a.com"], to: original)
        let twice = HostsFile.apply(domains: ["a.com"], to: once)
        XCTAssertEqual(once, twice)
        XCTAssertEqual(twice.components(separatedBy: "# LockedOut BEGIN").count, 2)
        XCTAssertEqual(twice.components(separatedBy: "0.0.0.0 a.com").count, 2)
    }

    func testRepairsDuplicateSections() {
        let damaged = original + HostsFile.section(for: ["x.com"]) + "\n" + HostsFile.section(for: ["y.com"]) + "\n"
        let fixed = HostsFile.apply(domains: ["z.com"], to: damaged)
        XCTAssertEqual(HostsFile.currentDomains(in: fixed), ["z.com"])
        XCTAssertEqual(fixed.components(separatedBy: "# LockedOut BEGIN").count, 2)
    }

    func testUnterminatedSectionKeepsUserLines() {
        let damaged = original + "# LockedOut BEGIN\n0.0.0.0 x.com\n:: x.com\n192.168.1.2 printer.local\n"
        let fixed = HostsFile.apply(domains: [], to: damaged)
        XCTAssertTrue(fixed.contains("192.168.1.2 printer.local"))
        XCTAssertFalse(fixed.contains("x.com"))
        XCTAssertFalse(fixed.contains("LockedOut"))
    }

    func testForeignLineInsideSectionIsKept() {
        let damaged = original + "# LockedOut BEGIN\n0.0.0.0 x.com\n1.2.3.4 mine.local\n# LockedOut END\n"
        let fixed = HostsFile.apply(domains: [], to: damaged)
        XCTAssertTrue(fixed.contains("1.2.3.4 mine.local"))
        XCTAssertFalse(fixed.contains("LockedOut"))
    }

    func testEmptyFile() {
        XCTAssertEqual(HostsFile.apply(domains: [], to: ""), "")
        XCTAssertTrue(HostsFile.apply(domains: ["a.com"], to: "").hasPrefix("# LockedOut BEGIN"))
    }

    func testDomainsFromPolicy() {
        let list = Blocklist(name: "x", websites: [
            WebRule("reddit.com"), WebRule("youtube.com"), WebRule("x.com/home"), WebRule("*.tumblr.com"),
            WebRule("icloud.com"), WebRule("192.168.1.1"),
        ], exceptions: [WebRule("youtube.com/watch?v=LECTURE")])
        let g = PolicyGroup(source: ActiveSource(id: UUID(), kind: .session, name: "", until: nil, enforced: false), blocklist: list)
        let d = HostsFile.domains(for: ActivePolicy(groups: [g]))
        XCTAssertEqual(d, ["reddit.com", "www.reddit.com", "m.reddit.com", "mobile.reddit.com"])
    }
}

final class LockTests: XCTestCase {
    func lock(id: UUID = UUID(), until: Date, now: Date) -> EnforcedLock {
        let list = Blocklist(name: "Messaging", apps: [.bundle("com.apple.MobileSMS", name: "Messages")])
        let src = ActiveSource(id: UUID(), kind: .session, name: "Deep Work", until: until, enforced: true)
        let policy = ActivePolicy(groups: [PolicyGroup(source: src, blocklist: list)], sources: [src])
        return EnforcedLock(id: id, ownerUID: 501, createdAt: now, until: until, reason: "Deep Work", policy: policy)
    }

    func testAddValidatesAndOnlyExtends() throws {
        let now = T.date(7, 9)
        var book = LockBook()
        XCTAssertThrowsError(try book.add(lock(until: now, now: now), now: now)) { XCTAssertEqual($0 as? LockError, .alreadyEnded) }
        XCTAssertThrowsError(try book.add(lock(until: now.addingTimeInterval(40 * 86_400), now: now), now: now))

        let id = UUID()
        try book.add(lock(id: id, until: T.date(7, 11), now: now), now: now)
        try book.add(lock(id: id, until: T.date(7, 10), now: now), now: now)     // can't shorten
        XCTAssertEqual(book.locks.count, 1)
        XCTAssertEqual(book.locks[0].until, T.date(7, 11))
        try book.add(lock(id: id, until: T.date(7, 12), now: now), now: now)     // can extend
        XCTAssertEqual(book.locks[0].until, T.date(7, 12))
        XCTAssertEqual(book.locks[0].policy.sources.first?.until, T.date(7, 12))
    }

    func testEmptyLockIsRejected() {
        var book = LockBook()
        let empty = EnforcedLock(id: UUID(), ownerUID: 501, createdAt: T.date(7, 9), until: T.date(7, 10), reason: "", policy: ActivePolicy())
        XCTAssertThrowsError(try book.add(empty, now: T.date(7, 9)))
    }

    func testLocksOverrideConfigEdits() throws {
        let now = T.date(7, 9)
        var book = LockBook()
        try book.add(lock(until: T.date(7, 11), now: now), now: now)
        // The user deletes every blocklist from config.json…
        let p = PolicyEngine.evaluate(config: LockedOutConfig(), locks: book.active(for: 501, at: now), at: now)
        // …but the lock still blocks Messages.
        XCTAssertTrue(p.isEnforced)
        XCTAssertEqual(p.enforcedUntil, T.date(7, 11))
        XCTAssertNotNil(p.appBlock(for: AppIdentity(name: "Messages", bundleID: "com.apple.MobileSMS", path: nil)))
        // Other users aren't affected.
        XCTAssertTrue(book.active(for: 502, at: now).isEmpty)
    }

    func testPruneAndExpiry() throws {
        let now = T.date(7, 9)
        var book = LockBook()
        try book.add(lock(until: T.date(7, 10), now: now), now: now)
        XCTAssertFalse(book.prune(now: T.date(7, 9, 59)))
        XCTAssertTrue(book.prune(now: T.date(7, 10)))
        XCTAssertTrue(book.locks.isEmpty)
    }

    func testClockJumpCompensation() throws {
        let now = T.date(7, 9)
        var book = LockBook()
        try book.add(lock(until: T.date(7, 10), now: now), now: now)
        // Normal drift is ignored.
        XCTAssertEqual(book.compensateClockJump(wallDelta: 61, monotonicDelta: 1), 0)
        // Someone sets the clock 3 hours ahead during a 1-second tick.
        let skew = book.compensateClockJump(wallDelta: 3 * 3600 + 1, monotonicDelta: 1)
        XCTAssertEqual(skew, 3 * 3600)
        XCTAssertEqual(book.locks[0].until, T.date(7, 13))
        // Setting the clock back doesn't shorten anything.
        XCTAssertEqual(book.compensateClockJump(wallDelta: -3600, monotonicDelta: 1), 0)
    }

    func testLockRoundTripsThroughJSON() throws {
        let now = T.date(7, 9)
        let l = lock(until: T.date(7, 10), now: now)
        let data = try JSONStore.encoder().encode(DaemonRequest.lock(l))
        XCTAssertEqual(try JSONStore.decoder().decode(DaemonRequest.self, from: data), .lock(l))
    }
}

final class StorageTests: XCTestCase {
    var dir: String!

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "lockedout-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    func testAtomicWritePreservesModeAndLeavesNoTempFiles() throws {
        let path = dir + "/hosts"
        try AtomicFile.write(Data("one\n".utf8), to: path, mode: 0o644)
        try AtomicFile.write(Data("two\n".utf8), to: path, mode: 0o600)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "two\n")
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["hosts"])
    }

    func testReadRefusesSymlinksAndHugeFiles() throws {
        let target = dir + "/target"
        try Data("x".utf8).write(to: URL(fileURLWithPath: target))
        try FileManager.default.createSymbolicLink(atPath: dir + "/link", withDestinationPath: target)
        XCTAssertThrowsError(try AtomicFile.read(dir + "/link"))
        XCTAssertEqual(try AtomicFile.read(target), Data("x".utf8))
        XCTAssertThrowsError(try AtomicFile.read(target, limit: 0))
    }

    func testConfigRoundTripAndForwardCompatibility() throws {
        var config = LockedOutConfig.initial()
        config.sessions.append(FocusSession(name: "Long", blocklistIDs: [], start: T.date(7, 9),
                                            end: T.date(7, 9).addingTimeInterval(FocusSession.maximumDuration)))
        let path = dir + "/config.json"
        try JSONStore.save(config, to: path)
        XCTAssertEqual(try JSONStore.load(LockedOutConfig.self, from: path), config)

        // Older/partial files still load with defaults.
        let partial = #"{"blocklists":[{"name":"Old","websites":[{"id":"\#(UUID())","pattern":"x.com","kind":"wholeSite"}]}],"futureKey":1}"#
        let decoded = try JSONStore.decoder().decode(LockedOutConfig.self, from: Data(partial.utf8))
        XCTAssertEqual(decoded.blocklists.first?.name, "Old")
        XCTAssertEqual(decoded.blocklists.first?.method, .close)
    }

    func testReadAcrossChunksAtSizeLimit() throws {
        let path = dir + "/large"
        let data = Data(repeating: 42, count: 150_000)
        try AtomicFile.write(data, to: path)
        XCTAssertEqual(try AtomicFile.read(path, limit: data.count), data)
        XCTAssertThrowsError(try AtomicFile.read(path, limit: data.count - 1))
    }

    func testSignatureChangesOnWrite() throws {
        let path = dir + "/c.json"
        XCTAssertNil(AtomicFile.signature(path))
        try AtomicFile.write(Data("a".utf8), to: path)
        let s1 = AtomicFile.signature(path)
        try AtomicFile.write(Data("bb".utf8), to: path)
        XCTAssertNotEqual(s1, AtomicFile.signature(path))
    }
}

final class RuleListTextTests: XCTestCase {
    func testParse() {
        let text = """
        # My list
        reddit.com
        youtube.com/shorts
        allow: reddit.com/r/learnprogramming
        keyword: gossip
        keyword: x
        app: com.hnc.Discord
        regex: ^x\\.com/home
        not a url

        """
        let p = RuleListText.parse(text)
        XCTAssertEqual(p.websites.map(\.pattern), ["reddit.com", "youtube.com/shorts", "^x\\.com/home"])
        XCTAssertEqual(p.websites.map(\.kind), [.wholeSite, .pathPrefix, .regex])
        XCTAssertEqual(p.exceptions.map(\.pattern), ["reddit.com/r/learnprogramming"])
        XCTAssertEqual(p.keywords, ["gossip"])
        XCTAssertEqual(p.apps.map(\.value), ["com.hnc.Discord"])
        XCTAssertEqual(p.problems.map(\.line), [6, 9])
    }

    func testExportImportRoundTrip() {
        let list = Blocklist(name: "Mine", websites: [WebRule("reddit.com"), WebRule("regex:^a\\.com")],
                             exceptions: [WebRule("reddit.com/r/swift")], apps: [.bundle("com.hnc.Discord", name: "Discord")],
                             keywords: ["gossip"])
        let parsed = RuleListText.parse(RuleListText.export(list))
        XCTAssertEqual(parsed.websites.map(\.pattern), list.websites.map(\.pattern))
        XCTAssertEqual(parsed.websites.map(\.kind), list.websites.map(\.kind))
        XCTAssertEqual(parsed.exceptions.map(\.pattern), list.exceptions.map(\.pattern))
        XCTAssertEqual(parsed.keywords, list.keywords)
        XCTAssertEqual(parsed.apps.map(\.value), list.apps.map(\.value))
        XCTAssertTrue(parsed.problems.isEmpty)
    }
}
