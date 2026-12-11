import XCTest
@testable import LockedOutCore

final class StatsTests: XCTestCase {
    static let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c }()

    func testRecordAndRecent() {
        var s = UsageStats()
        let now = Self.cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!
        s.update(now, calendar: Self.cal) { $0.apps["Safari", default: 0] += 60; $0.blocks += 1 }
        s.update(now, calendar: Self.cal) { $0.apps["Safari", default: 0] += 30; $0.apps["Notes", default: 0] += 10 }
        let today = s.day(now, calendar: Self.cal)
        XCTAssertEqual(today.apps["Safari"], 90)
        XCTAssertEqual(today.activeSeconds, 100)
        XCTAssertEqual(today.blocks, 1)
        XCTAssertEqual(today.top(\.apps, 1).first?.name, "Safari")
        let week = s.recent(7, endingAt: now, calendar: Self.cal)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.last?.day.blocks, 1)
        XCTAssertEqual(week.first?.day.blocks, 0)
    }

    func testPrune() {
        var s = UsageStats()
        let now = Self.cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!
        let old = Self.cal.date(byAdding: .day, value: -90, to: now)!
        s.update(old, calendar: Self.cal) { $0.blocks = 3 }
        s.update(now, calendar: Self.cal) { $0.blocks = 1 }
        s.prune(now: now, calendar: Self.cal)
        XCTAssertEqual(s.days.count, 1)
    }

    func testPassword() {
        let stored = PasswordHasher.hash("hunter2")
        XCTAssertTrue(PasswordHasher.verify("hunter2", against: stored))
        XCTAssertFalse(PasswordHasher.verify("hunter3", against: stored))
        XCTAssertNotEqual(PasswordHasher.hash("same"), PasswordHasher.hash("same"), "salted")
        XCTAssertFalse(PasswordHasher.verify("x", against: "garbage"))
    }
}
