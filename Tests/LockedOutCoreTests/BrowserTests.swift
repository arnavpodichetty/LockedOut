import XCTest
@testable import LockedOutCore

final class BrowserTests: XCTestCase {
    func testCatalogLookup() {
        XCTAssertEqual(BrowserCatalog.info(bundleID: "com.google.chrome")?.family, .chromium)
        XCTAssertEqual(BrowserCatalog.info(bundleID: "com.apple.Safari")?.family, .safari)
        XCTAssertEqual(BrowserCatalog.info(bundleID: "app.zen-browser.zen")?.family, .unreadable)
        XCTAssertNil(BrowserCatalog.info(bundleID: "com.apple.MobileSMS"))
        XCTAssertNil(BrowserCatalog.info(bundleID: nil))
    }

    func testLiteralEscaping() {
        XCTAssertEqual(BrowserScripts.literal(#"a"b\c"#), #""a\"b\\c""#)
        XCTAssertEqual(BrowserScripts.literal("x\ny"), #""x y""#)
        XCTAssertEqual(BrowserScripts.literal("\u{7}z"), #""z""#)
    }

    func testUnreadableHasNoScripts() {
        let zen = BrowserCatalog.info(bundleID: "app.zen-browser.zen")!
        XCTAssertNil(BrowserScripts.frontTab(zen))
        XCTAssertNil(BrowserScripts.allTabs(zen))
        XCTAssertNil(BrowserScripts.redirect(zen, target: .front, expectedURL: "a", destination: "b"))
    }

    /// Compiles every script against each installed browser's real AppleScript dictionary.
    /// osacompile reads the dictionary from the app bundle; it sends no events.
    func testScriptsCompileForInstalledBrowsers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lockedout-scripts-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var compiled = 0
        for b in BrowserCatalog.all where b.family != .unreadable {
            guard NSWorkspaceLite.isInstalled(b.bundleID) else { continue }
            let scripts = [
                BrowserScripts.frontTab(b)!, BrowserScripts.allTabs(b)!,
                BrowserScripts.redirect(b, target: .front, expectedURL: #"https://x.com/"q"#, destination: "file:///tmp/a.html?u=1")!,
                BrowserScripts.redirect(b, target: .tab(window: 1, tab: 2), expectedURL: "u", destination: "d")!,
            ]
            for (i, s) in scripts.enumerated() {
                let src = dir.appendingPathComponent("\(b.bundleID)-\(i).applescript")
                try s.write(to: src, atomically: true, encoding: .utf8)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
                p.arguments = ["-o", dir.appendingPathComponent("\(b.bundleID)-\(i).scpt").path, src.path]
                let err = Pipe(); p.standardError = err
                try p.run(); p.waitUntilExit()
                let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                XCTAssertEqual(p.terminationStatus, 0, "\(b.name) script \(i): \(msg)\n\(s)")
                compiled += 1
            }
        }
        if compiled == 0 { throw XCTSkip("No supported browsers installed") }
    }
}

/// Finds apps by bundle ID without AppKit (LaunchServices via mdfind).
enum NSWorkspaceLite {
    static func isInstalled(_ bundleID: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["kMDItemCFBundleIdentifier == '\(bundleID)'"]
        let out = Pipe(); p.standardOutput = out
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return !out.fileHandleForReading.readDataToEndOfFile().isEmpty
    }
}

final class WebEnforcementTests: XCTestCase {
    private func policy(_ list: Blocklist) -> ActivePolicy {
        let src = ActiveSource(id: UUID(), kind: .session, name: "Test", until: nil, enforced: false)
        return ActivePolicy(groups: [PolicyGroup(source: src, blocklist: list)], sources: [src])
    }

    func testWholeSitesAreCoveredByHosts() {
        var list = Blocklist(name: "Sites")
        list.websites = [WebRule("discord.com"), WebRule("web.whatsapp.com")]
        XCTAssertFalse(WebEnforcement.needsPageInspection(policy(list)))
    }

    func testPageLevelRulesNeedInspection() {
        var list = Blocklist(name: "Shorts")
        list.websites = [WebRule("discord.com"), WebRule("youtube.com/shorts")]
        XCTAssertTrue(WebEnforcement.needsPageInspection(policy(list)))

        var keywords = Blocklist(name: "Words")
        keywords.keywords = ["casino"]
        XCTAssertTrue(WebEnforcement.needsPageInspection(policy(keywords)))

        var withException = Blocklist(name: "Ex")
        withException.websites = [WebRule("youtube.com")]
        withException.exceptions = [WebRule("youtube.com/watch?v=abc")]
        XCTAssertTrue(WebEnforcement.needsPageInspection(policy(withException)))

    }

    func testNeverBlockedDomainsNeedInspection() {
        var list = Blocklist(name: "Apple")
        list.websites = [WebRule("apple.com")]   // hosts never lists apple.com
        XCTAssertTrue(WebEnforcement.needsPageInspection(policy(list)))
    }

    func testNoWebRulesNeedsNothing() {
        var list = Blocklist(name: "Apps")
        list.apps = [AppRule(displayName: "Messages", value: "com.apple.MobileSMS")]
        XCTAssertFalse(WebEnforcement.needsPageInspection(policy(list)))
    }
}
