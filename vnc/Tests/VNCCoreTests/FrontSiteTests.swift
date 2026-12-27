import XCTest
@testable import VNCCore

final class FrontSiteTests: XCTestCase {
    func testOnlyTheLowerCaseHostRemains() {
        XCTAssertEqual(FrontSite.host(of: "https://user:pass@GitHub.com:8443/settings/billing?x=1#y"), "github.com")
        XCTAssertEqual(FrontSite.host(of: "HTTP://Example.COM/path"), "example.com")
        XCTAssertEqual(FrontSite.host(of: "https://[::1]:8080/x"), "::1")
    }

    func testInternationalDomainNamesAreLowercasePunycode() {
        XCTAssertEqual(FrontSite.host(of: "https://Bücher.example/path"), "xn--bcher-kva.example")
        XCTAssertEqual(FrontSite.host(of: "https://XN--BCHER-KVA.example/x"), "xn--bcher-kva.example")
    }

    func testWwwAndTrailingDotAreIgnoredForTheSiteCheck() {
        XCTAssertTrue(FrontSite.same("github.com", "www.GitHub.com."))
        XCTAssertFalse(FrontSite.same("github.com", "gitlab.com"))
        XCTAssertFalse(FrontSite.same("github.com", ""))
        XCTAssertNil(FrontSite.refusal(required: "github.com", host: "www.github.com", sent: false))
        XCTAssertEqual(FrontSite.refusal(required: "github.com", host: "gitlab.com", sent: false),
                       "the page is not on github.com any more; nothing was clicked")
        XCTAssertEqual(FrontSite.refusal(required: "github.com", host: "", sent: false),
                       "the page is not on github.com any more; nothing was clicked")
        XCTAssertEqual(FrontSite.refusal(required: "github.com", host: "gitlab.com", sent: true),
                       "the page is not on github.com any more")
    }

    func testTypingReadsTheSiteBeforeTheFirstCharacterReturnOrTabAndOtherwiseEveryQuarterSecond() {
        XCTAssertTrue(SiteCheck.typingDue(sent: false, character: "a", sinceLast: 0))
        XCTAssertFalse(SiteCheck.typingDue(sent: true, character: "a", sinceLast: 0.24))
        XCTAssertTrue(SiteCheck.typingDue(sent: true, character: "a", sinceLast: 0.25))
        XCTAssertTrue(SiteCheck.typingDue(sent: true, character: "\n", sinceLast: 0))
        XCTAssertTrue(SiteCheck.typingDue(sent: true, character: "\t", sinceLast: 0))
    }

    func testOtherSchemesAndEmptyHaveNoHost() {
        for address in ["", "file:///tmp/a", "about:blank", "data:text/html,hi", "blob:https://github.com/id", "https://"] {
            XCTAssertEqual(FrontSite.host(of: address), "", address)
        }
    }
}
