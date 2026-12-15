import XCTest
@testable import LockedOutCore

final class SessionReasonTests: XCTestCase {
    func testSavingRequiresBothOptions() throws {
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(settings.saveReasons)
        settings.intentionalAccess = true
        XCTAssertNil(SessionReason("Lunch", action: .end, settings: settings))
        settings.saveReasons = true
        let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertNotNil(SessionReason("Lunch", action: .end, settings: restored))
        settings.intentionalAccess = false
        XCTAssertNil(SessionReason("Lunch", action: .end, settings: settings))
    }

    func testBlankReasonsAreNeverRecorded() {
        var settings = AppSettings()
        settings.intentionalAccess = true
        settings.saveReasons = true
        for reason in ["", "   ", "\t\n", "\u{00A0}"] {
            XCTAssertFalse(settings.acceptsReason(reason))
            XCTAssertNil(SessionReason(reason, action: .restart, settings: settings))
        }
    }

    func testHistoryKeepsMultilineReasonsAndActions() throws {
        var settings = AppSettings()
        settings.intentionalAccess = true
        settings.saveReasons = true
        let text = "Check a message\n" + String(repeating: "long note ", count: 60) + "✓"
        let actions: [SessionReason.Action] = [.end, .restart, .takeBreak(5)]
        let entries = try actions.map {
            try XCTUnwrap(SessionReason("  " + text + "\n", action: $0, settings: settings,
                                        date: Date(timeIntervalSince1970: 1_800_000_000)))
        }
        let restored = try JSONStore.decoder().decode([SessionReason].self, from: JSONStore.encoder().encode(entries))
        XCTAssertEqual(restored, entries)
        XCTAssertEqual(restored.map(\.action), actions)
        XCTAssertTrue(restored.allSatisfy { $0.text == text })
    }
}
