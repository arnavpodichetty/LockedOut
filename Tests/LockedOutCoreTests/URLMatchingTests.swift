import XCTest
@testable import LockedOutCore

final class URLNormalizationTests: XCTestCase {
    func testLowercasesHostAndStripsPrefixes() {
        let n = NormalizedURL("HTTPS://WWW.YouTube.com/Shorts/ABC/")!
        XCTAssertEqual(n.host, "youtube.com")
        XCTAssertEqual(n.path, "/shorts/abc")
        XCTAssertEqual(NormalizedURL("https://m.facebook.com/reel/1")!.host, "facebook.com")
        XCTAssertEqual(NormalizedURL("mobile.twitter.com/home")!.host, "twitter.com")
        XCTAssertEqual(NormalizedURL("www.m.example.com")!.host, "example.com")
    }

    func testDoesNotStripToBareTLD() {
        XCTAssertEqual(NormalizedURL("http://m.com/x")!.host, "m.com")
        XCTAssertEqual(NormalizedURL("www.com")!.host, "www.com")
    }

    func testSchemeLessAndProtocolRelative() {
        XCTAssertEqual(NormalizedURL("reddit.com/r/all")!.matchString, "reddit.com/r/all")
        XCTAssertEqual(NormalizedURL("//reddit.com/r/all")!.matchString, "reddit.com/r/all")
    }

    func testHttpAndHttpsAreEquivalent() {
        XCTAssertEqual(NormalizedURL("http://x.com/home")!.matchString, NormalizedURL("https://x.com/home")!.matchString)
        XCTAssertTrue(NormalizedURL("http://x.com")!.isWeb)
        XCTAssertTrue(NormalizedURL("https://x.com")!.isWeb)
    }

    func testIgnoresFragmentPortUserinfoAndTrailingSlash() {
        let n = NormalizedURL("https://user:pw@www.Example.com:8443/a/b///?q=1#section")!
        XCTAssertEqual(n.host, "example.com")
        XCTAssertEqual(n.path, "/a/b")
        XCTAssertEqual(n.query, "q=1")
        XCTAssertEqual(NormalizedURL("https://example.com/")!.path, "")
        XCTAssertEqual(NormalizedURL("https://example.com./")!.host, "example.com")
    }

    func testPercentDecoding() {
        let n = NormalizedURL("https://www.google.com/search?q=best%20reddit%2Bposts&hl=en")!
        XCTAssertEqual(n.query, "q=best reddit+posts&hl=en")
        XCTAssertEqual(NormalizedURL("https://google.com/search?q=hello+world")!.query, "q=hello world")
        XCTAssertEqual(NormalizedURL("https://example.com/%7Euser/%2541")!.path, "/~user/a")  // double-encoded %41 → A
    }

    func testNonWebSchemes() {
        XCTAssertFalse(NormalizedURL("about:blank")!.isWeb)
        XCTAssertFalse(NormalizedURL("chrome://settings")!.isWeb)
        XCTAssertFalse(NormalizedURL("file:///Users/me/a.html")!.isWeb)
        XCTAssertNil(NormalizedURL("   "))
    }

    func testQueryItems() {
        let items = NormalizedURL("youtube.com/watch?v=abc&list=PL1&t")!.queryItems
        XCTAssertEqual(items.map(\.name), ["v", "list", "t"])
        XCTAssertEqual(items.map(\.value), ["abc", "pl1", ""])
    }
}

final class WebRuleKindDetectionTests: XCTestCase {
    func testDetection() {
        XCTAssertEqual(WebRule.detectKind("reddit.com"), .wholeSite)
        XCTAssertEqual(WebRule.detectKind("reddit.com/"), .wholeSite)
        XCTAssertEqual(WebRule.detectKind("*.reddit.com"), .subdomainsOnly)
        XCTAssertEqual(WebRule.detectKind("https://www.youtube.com/feed/trending"), .exactPage)
        XCTAssertEqual(WebRule.detectKind("youtube.com/shorts"), .pathPrefix)
        XCTAssertEqual(WebRule.detectKind("x.com/home"), .pathPrefix)
        XCTAssertEqual(WebRule.detectKind("*.reddit.com/r/*/comments/*"), .wildcard)
        XCTAssertEqual(WebRule.detectKind("google.com/search?*q=*reddit*"), .query)
        XCTAssertEqual(WebRule.detectKind("youtube.com/watch?*list=*"), .query)
        XCTAssertEqual(WebRule.detectKind("regex:^x\\.com"), .regex)
        XCTAssertEqual(WebRule.detectKind("/^x\\.com/"), .regex)
    }

    func testRegexPrefixIsStripped() {
        XCTAssertEqual(WebRule("regex: ^x\\.com/home").pattern, "^x\\.com/home")
        XCTAssertEqual(WebRule("/^x\\.com/").pattern, "^x\\.com")
    }

    func testValidation() {
        XCTAssertNil(WebRule("reddit.com").validationError)
        XCTAssertNotNil(WebRule("not a site").validationError)
        XCTAssertNotNil(WebRule("regex:(unclosed").validationError)
        XCTAssertNotNil(WebRule("", kind: .wholeSite).validationError)
        XCTAssertNil(WebRule("youtube.com/watch?*list=*").validationError)
    }
}

final class WebRuleMatchingTests: XCTestCase {
    func m(_ pattern: String, _ url: String, kind: WebRuleKind? = nil, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let rule = WebRule(pattern, kind: kind)
        XCTAssertNil(rule.validationError, "rule \(pattern) invalid", file: file, line: line)
        return CompiledWebRule(rule).matches(NormalizedURL(url)!)
    }

    func testWholeSiteIncludesSubdomains() {
        XCTAssertTrue(m("reddit.com", "https://reddit.com"))
        XCTAssertTrue(m("reddit.com", "https://www.reddit.com/r/swift"))
        XCTAssertTrue(m("reddit.com", "https://old.reddit.com/"))
        XCTAssertTrue(m("www.reddit.com", "https://old.reddit.com/"))
        XCTAssertFalse(m("reddit.com", "https://notreddit.com"))
        XCTAssertFalse(m("reddit.com", "https://reddit.com.evil.io"))
        // With a scheme, the rule is an exact page (the front page only).
        XCTAssertFalse(m("https://reddit.com/", "http://reddit.com/x"))
        XCTAssertTrue(m("https://reddit.com/", "http://www.reddit.com/?feed=home"))
    }

    func testSubdomainsOnly() {
        XCTAssertTrue(m("*.reddit.com", "https://old.reddit.com"))
        XCTAssertTrue(m("*.reddit.com", "https://a.b.reddit.com/x"))
        XCTAssertFalse(m("*.reddit.com", "https://reddit.com"))
        XCTAssertFalse(m("*.reddit.com", "https://www.reddit.com"))   // www is the bare site after normalization
    }

    func testExactPage() {
        let p = "https://www.youtube.com/feed/trending"
        XCTAssertTrue(m(p, "https://youtube.com/feed/trending"))
        XCTAssertTrue(m(p, "http://m.youtube.com/feed/trending/"))
        XCTAssertTrue(m(p, "https://youtube.com/feed/trending?bp=abc"))    // extra params ignored
        XCTAssertTrue(m(p, "https://youtube.com/feed/trending#top"))
        XCTAssertFalse(m(p, "https://youtube.com/feed/trending/music"))
        XCTAssertFalse(m(p, "https://music.youtube.com/feed/trending"))
        XCTAssertFalse(m(p, "https://youtube.com/feed"))
    }

    func testExactPageWithQueryRequiresParams() {
        let p = "https://youtube.com/watch?v=LECTURE1"
        XCTAssertTrue(m(p, "https://www.youtube.com/watch?v=lecture1"))
        XCTAssertTrue(m(p, "https://www.youtube.com/watch?t=30s&v=lecture1"))
        XCTAssertFalse(m(p, "https://www.youtube.com/watch?v=other"))
        XCTAssertFalse(m(p, "https://www.youtube.com/watch"))
    }

    func testPathPrefixIsSegmentAware() {
        XCTAssertTrue(m("youtube.com/shorts", "https://www.youtube.com/shorts"))
        XCTAssertTrue(m("youtube.com/shorts", "https://www.youtube.com/shorts/abc123?feature=share"))
        XCTAssertTrue(m("youtube.com/shorts", "https://m.youtube.com/shorts/abc123"))
        XCTAssertFalse(m("youtube.com/shorts", "https://www.youtube.com/shortsfan"))
        XCTAssertFalse(m("youtube.com/shorts", "https://www.youtube.com/watch?v=shorts"))
        XCTAssertTrue(m("reddit.com/r/all", "https://www.reddit.com/r/all/top"))
        XCTAssertTrue(m("reddit.com/r/all", "https://www.reddit.com/R/All"))
        XCTAssertFalse(m("reddit.com/r/all", "https://www.reddit.com/r/allthingsdogs"))
        XCTAssertTrue(m("x.com/home", "https://x.com/home"))
        XCTAssertFalse(m("x.com/home", "https://x.com/someone"))
    }

    func testWildcard() {
        let p = "*.reddit.com/r/*/comments/*"
        XCTAssertTrue(m(p, "https://www.reddit.com/r/swift/comments/abc/title/"))
        XCTAssertTrue(m(p, "https://old.reddit.com/r/swift/comments/abc"))
        XCTAssertFalse(m(p, "https://www.reddit.com/r/swift/"))
        XCTAssertFalse(m(p, "https://www.reddit.com/r/swift/comments"))
        XCTAssertTrue(m("youtube.com/@*/shorts", "https://youtube.com/@channel/shorts"))
        XCTAssertTrue(m("*tube.com/*", "https://youtube.com/x"))
    }

    func testQueryMatch() {
        let p = "google.com/search?*q=*reddit*"
        XCTAssertTrue(m(p, "https://www.google.com/search?client=safari&q=best+Reddit+posts"))
        XCTAssertTrue(m(p, "https://www.google.com/search?q=reddit"))
        XCTAssertTrue(m(p, "https://www.google.com/search?q=%72eddit"))     // percent-encoded "r"
        XCTAssertFalse(m(p, "https://www.google.com/search?q=swift"))
        XCTAssertFalse(m(p, "https://www.google.com/maps?q=reddit"))
        XCTAssertFalse(m(p, "https://www.google.com/search"))

        let list = "youtube.com/watch?*list=*"
        XCTAssertTrue(m(list, "https://www.youtube.com/watch?v=abc&list=PL123"))
        XCTAssertFalse(m(list, "https://www.youtube.com/watch?v=abc"))
    }

    func testQueryParamsWithoutWildcard() {
        XCTAssertTrue(m("example.com/go?to=https://other.com", "https://example.com/go?to=https://other.com"))
        XCTAssertFalse(m("example.com/go?to=https://other.com", "https://other.com/?x=1"))
        XCTAssertTrue(m("youtube.com/watch?list=", "https://youtube.com/watch?v=1&list=abc"))
        XCTAssertFalse(m("youtube.com/watch?list=", "https://youtube.com/watch?v=1"))
        XCTAssertTrue(m("youtube.com/watch?v=abc", "https://youtube.com/watch?v=abc&t=1", kind: .query))
    }

    func testRegex() {
        XCTAssertTrue(m("regex:^youtube\\.com/watch\\?.*list=", "https://www.youtube.com/watch?v=1&list=2"))
        XCTAssertFalse(m("regex:^youtube\\.com/watch\\?.*list=", "https://www.youtube.com/watch?v=1"))
        XCTAssertTrue(m("regex:/r/(all|popular)$", "https://reddit.com/r/Popular/"))
    }

    func testNonWebURLsNeverMatch() {
        XCTAssertFalse(m("*", "chrome://settings", kind: .wildcard))
        XCTAssertFalse(m("regex:.*", "about:blank"))
    }
}

final class WebPolicyTests: XCTestCase {
    func group(_ list: Blocklist, name: String = "Test") -> PolicyGroup {
        PolicyGroup(source: ActiveSource(id: UUID(), kind: .session, name: name, until: nil, enforced: false), blocklist: list)
    }

    func testExceptionsBeatBlocks() {
        let list = Blocklist(name: "Video", websites: [WebRule("youtube.com"), WebRule("reddit.com")],
                             exceptions: [WebRule("youtube.com/watch?v=LECTURE"), WebRule("reddit.com/r/learnprogramming")])
        let matcher = WebPolicyMatcher(groups: [group(list)])
        XCTAssertTrue(matcher.evaluate(url: "https://youtube.com/").isBlocked)
        XCTAssertTrue(matcher.evaluate(url: "https://youtube.com/watch?v=other").isBlocked)
        XCTAssertEqual(matcher.evaluate(url: "https://www.youtube.com/watch?v=lecture&t=60"),
                       .allowedByException(list.exceptions[0]))
        XCTAssertEqual(matcher.evaluate(url: "https://reddit.com/r/learnprogramming/comments/x"),
                       .allowedByException(list.exceptions[1]))
        XCTAssertTrue(matcher.evaluate(url: "https://reddit.com/r/all").isBlocked)
    }

    func testExceptionsOnlyApplyToTheirOwnGroup() {
        let locked = Blocklist(name: "Locked", websites: [WebRule("youtube.com")])
        let loose = Blocklist(name: "Loose", websites: [WebRule("reddit.com")], exceptions: [WebRule("youtube.com")])
        let matcher = WebPolicyMatcher(groups: [group(loose), group(locked)])
        XCTAssertTrue(matcher.evaluate(url: "https://youtube.com/watch?v=1").isBlocked)
    }

    func testKeywordsMatchURLQueryAndTitle() {
        let list = Blocklist(name: "Words", keywords: ["reddit", "celebrity gossip"])
        let matcher = WebPolicyMatcher(groups: [group(list)])
        XCTAssertTrue(matcher.evaluate(url: "https://duckduckgo.com/?q=reddit+swift").isBlocked)
        XCTAssertTrue(matcher.evaluate(url: "https://www.google.com/search?q=celebrity%20gossip").isBlocked)
        XCTAssertTrue(matcher.evaluate(url: "https://news.example/a", title: "Celebrity Gossip Today").isBlocked)
        XCTAssertFalse(matcher.evaluate(url: "https://swift.org", title: "Swift").isBlocked)
        if case .blocked(let r) = matcher.evaluate(url: "https://x.io/?q=reddit") {
            XCTAssertEqual(r.summary, "Keyword: reddit")
        } else { XCTFail() }
    }

    func testExceptionsBeatKeywords() {
        let list = Blocklist(name: "Words", exceptions: [WebRule("reddit.com/r/learnprogramming")], keywords: ["reddit"])
        let matcher = WebPolicyMatcher(groups: [group(list)])
        XCTAssertFalse(matcher.evaluate(url: "https://reddit.com/r/learnprogramming").isBlocked)
        XCTAssertTrue(matcher.evaluate(url: "https://reddit.com/r/funny").isBlocked)
    }

    func testBlockReasonCarriesRule() {
        let rule = WebRule("youtube.com/shorts")
        let matcher = WebPolicyMatcher(groups: [group(Blocklist(name: "Shorts", websites: [rule]), name: "Morning")])
        guard case .blocked(let r) = matcher.evaluate(url: "https://youtube.com/shorts/x") else { return XCTFail() }
        XCTAssertEqual(r.cause, .rule(rule))
        XCTAssertEqual(r.summary, "Path prefix: youtube.com/shorts")
        XCTAssertEqual(r.sourceName, "Morning")
        XCTAssertEqual(r.blocklistName, "Shorts")
    }

    /// Single-page apps change the URL without a page load (e.g. clicking a Short on the
    /// YouTube home page). Each URL the monitor reads is judged on its own.
    func testSPARouteChangesAreBlocked() {
        let matcher = WebPolicyMatcher(groups: [group(Blocklist(name: "Shorts", websites: [WebRule("youtube.com/shorts")]))])
        let timeline = ["https://www.youtube.com/", "https://www.youtube.com/#", "https://www.youtube.com/shorts/abc123",
                        "https://www.youtube.com/shorts/def456", "https://www.youtube.com/watch?v=xyz"]
        XCTAssertEqual(timeline.map { matcher.evaluate(url: $0).isBlocked }, [false, false, true, true, false])
    }

    func testRedirectsAreJudgedByFinalURL() {
        // Short links aren't blocked themselves; the browser monitor checks the tab's final URL.
        let matcher = WebPolicyMatcher(groups: [group(Blocklist(name: "R", websites: [WebRule("reddit.com")]))])
        XCTAssertFalse(matcher.evaluate(url: "https://t.co/abc").isBlocked)
        XCTAssertTrue(matcher.evaluate(url: "https://www.reddit.com/r/x").isBlocked)
    }

    func testBlockPageIsNeverBlocked() {
        let matcher = WebPolicyMatcher(groups: [group(Blocklist(name: "All", websites: [WebRule("*", kind: .wildcard)]))])
        XCTAssertFalse(matcher.evaluate(url: "http://localhost:7777/lockedout-block?u=x").isBlocked)
        XCTAssertTrue(matcher.evaluate(url: "https://localhost.example/lockedout-block").isBlocked)
    }
}
