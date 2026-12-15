import XCTest
@testable import LockedOutCore

final class DockPinsTests: XCTestCase {
    private let journal = NSTemporaryDirectory() + UUID().uuidString
    private var pins: [DockPins.Tile] = []
    private var writes = 0

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: journal)
        super.tearDown()
    }

    private func tile(_ id: Int, _ name: String) -> DockPins.Tile {
        ["GUID": id, "tile-type": "file-tile", "tile-data": [
            "file-label": name, "bundle-identifier": "com.apple." + name,
            "book": Data([1, 42]), "file-data": ["_CFURLString": "file:///System/Applications/\(name).app/"]
        ] as DockPins.Tile]
    }

    private func policy(_ names: [String]) -> ActivePolicy {
        let groups = names.map { name in
            PolicyGroup(source: ActiveSource(id: UUID(), kind: .session, name: name, until: nil, enforced: false),
                        blocklist: Blocklist(name: name, apps: [.bundle("com.apple." + name, name: name)]))
        }
        return ActivePolicy(groups: groups, sources: groups.map(\.source))
    }

    private func apply(_ names: String...) throws {
        try DockPins.update(policy: policy(names), journal: journal, read: { pins }) {
            writes += 1
            pins = $0
        }
    }

    private var ids: [Int] { pins.compactMap { $0["GUID"] as? Int } }

    func testOverlappingBlocksBreakAndResume() throws {
        pins = [tile(1, "finder"), tile(2, "MobileSMS"), tile(3, "Safari"), ["GUID": 4]]
        let original = pins
        try apply("MobileSMS", "Safari", "finder")
        XCTAssertEqual(ids, [1, 4])
        try apply("MobileSMS", "MobileSMS", "Safari")
        XCTAssertEqual(writes, 1)
        try apply("Safari")
        XCTAssertEqual(ids, [1, 2, 4])
        try apply()
        XCTAssertTrue(NSArray(array: pins).isEqual(to: original))
        try apply("MobileSMS")
        pins.insert(tile(5, "Notes"), at: 0)
        try apply()
        XCTAssertEqual(ids, [5, 1, 2, 3, 4])
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal))
    }

    func testManualRepinWins() throws {
        pins = [tile(1, "MobileSMS"), tile(2, "Safari")]
        try apply("MobileSMS")
        pins.append(tile(3, "MobileSMS"))
        try apply()
        XCTAssertEqual(ids, [2, 3])
        XCTAssertEqual(writes, 1)
    }

    func testInterruptedWriteRecoversOnNextLaunch() throws {
        pins = [tile(1, "MobileSMS"), tile(2, "Safari")]
        XCTAssertThrowsError(try DockPins.update(policy: policy(["MobileSMS"]), journal: journal, read: { pins }) {
            pins = $0
            throw DockPins.Failure.unavailable
        })
        XCTAssertEqual(ids, [2])
        try apply()
        XCTAssertEqual(ids, [1, 2])
    }

    func testConcurrentDockEditAbortsWrite() throws {
        pins = [tile(1, "MobileSMS")]
        var reads = 0
        XCTAssertThrowsError(try DockPins.update(policy: policy(["MobileSMS"]), journal: journal, read: {
            reads += 1
            if reads == 2 { pins.append(tile(2, "Safari")) }
            return pins
        }, write: { _ in XCTFail("Overwrote a Dock edit") }))
        try apply()
        XCTAssertEqual(ids, [1, 2])
        XCTAssertEqual(writes, 0)
    }

    func testOldSettingsLeaveDockUntouched() throws {
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).hideBlockedDockApps)
        try DockPins.update(policy: ActivePolicy(), journal: journal, read: {
            XCTFail("Unexpected Dock read")
            return []
        }, write: { _ in XCTFail("Unexpected Dock write") })
    }
}
