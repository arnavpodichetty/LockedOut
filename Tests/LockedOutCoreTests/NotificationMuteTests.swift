import XCTest
@testable import LockedOutCore

final class NotificationMuteTests: XCTestCase {
    private let messages = 9523691534   // real flags: badge and allow both on

    func testMutesThenRestoresOnlyTheTwoBits() {
        var entries = [NotificationMute.Entry(bundleID: "com.apple.MobileSMS", path: "/System/Applications/Messages.app", flags: messages)]
        var ledger = NotificationMute.Ledger()

        XCTAssertEqual(NotificationMute.reconcile(&entries, ledger: &ledger) { _ in true }, [0])
        XCTAssertEqual(entries[0].flags & NotificationMute.mask, 0)
        XCTAssertEqual(entries[0].flags | NotificationMute.mask, messages | NotificationMute.mask)

        // Still blocked: nothing changes, and the saved original isn't overwritten.
        XCTAssertEqual(NotificationMute.reconcile(&entries, ledger: &ledger) { _ in true }, [])
        XCTAssertEqual(ledger.saved["com.apple.MobileSMS"], NotificationMute.mask)

        XCTAssertEqual(NotificationMute.reconcile(&entries, ledger: &ledger) { _ in false }, [0])
        XCTAssertEqual(entries[0].flags, messages)
        XCTAssertTrue(ledger.saved.isEmpty)
    }

    func testRestoresAnOriginallyOffBadgeAsOff() {
        let noBadge = messages & ~NotificationMute.badgeBit
        var entries = [NotificationMute.Entry(bundleID: "a", path: nil, flags: noBadge)]
        var ledger = NotificationMute.Ledger()
        NotificationMute.reconcile(&entries, ledger: &ledger) { _ in true }
        NotificationMute.reconcile(&entries, ledger: &ledger) { _ in false }
        XCTAssertEqual(entries[0].flags, noBadge)
    }

    func testLeavesUnblockedAndSystemEntriesAlone() {
        var entries = [
            NotificationMute.Entry(bundleID: "com.apple.mail", path: nil, flags: 276824078),
            NotificationMute.Entry(bundleID: "_SYSTEM_CENTER_:com.apple.sharingd", path: nil, flags: 41943575),
        ]
        var ledger = NotificationMute.Ledger()
        XCTAssertEqual(NotificationMute.reconcile(&entries, ledger: &ledger) { $0.bundleID.hasPrefix("_") }, [])
        XCTAssertEqual(entries.map(\.flags), [276824078, 41943575])
    }

    func testIdentityUsesTheAppName() {
        let e = NotificationMute.Entry(bundleID: "com.apple.MobileSMS", path: "/System/Applications/Messages.app", flags: 0)
        XCTAssertEqual(e.identity.name, "Messages")
    }
}
