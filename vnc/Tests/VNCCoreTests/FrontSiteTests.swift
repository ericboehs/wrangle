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

    func testOtherSchemesAndEmptyHaveNoHost() {
        for address in ["", "file:///tmp/a", "about:blank", "data:text/html,hi", "blob:https://github.com/id", "https://"] {
            XCTAssertEqual(FrontSite.host(of: address), "", address)
        }
    }
}
