import XCTest

@testable import VNCCore

final class LocalBatchTests: XCTestCase {
    func testOnlyPlainScrollProofInTheRequestedDirection() {
        XCTAssertTrue(WheelMove.down.proven(from: 0.1, to: 0.3))
        XCTAssertTrue(WheelMove.up.proven(from: 0.3, to: 0.1))
        XCTAssertFalse(WheelMove.down.proven(from: 0.3, to: 0.1))
        XCTAssertFalse(WheelMove.up.proven(from: 0.1, to: 0.1))
        XCTAssertFalse(WheelMove.up.proven(from: 0.1, to: -1))
        XCTAssertFalse(WheelMove.bottom.proven(from: 0.1, to: 0.9))
        XCTAssertFalse(WheelMove.top.proven(from: 0.2, to: 0.1))
    }

    func testBrowserBundleBoundaries() {
        XCTAssertTrue(Browsers.canReadSite("org.mozilla.firefoxdeveloperedition"))
        for id in ["com.operasoftware.OperaGX", "com.operasoftware.OperaDeveloper",
                   "com.operasoftware.OperaNext", "com.vivaldi.VivaldiSnapshot"] {
            XCTAssertTrue(Browsers.canReadSite(id), id)
            XCTAssertFalse(Browsers.isKnown(id), id)
        }
        XCTAssertTrue(Browsers.canReadSite("com.google.Chrome.beta"))
        XCTAssertFalse(Browsers.canReadSite("com.google.ChromeRemoteDesktop"))
        XCTAssertFalse(Browsers.canReadSite("com.apple.SafariHelper"))
    }

    func testOnlyGuardedTypingCanAskAboutTab() throws {
        let batch = #"[{"action":"type","text":"a\t "}]"#
        XCTAssertThrowsError(try LocalBatch.parse(batch))
        let parts = try LocalBatch.parse(batch, guarded: true)
        guard case .steps(let steps, _) = parts.first, case .type(_, let runs) = steps.first?.action else {
            return XCTFail("expected typing")
        }
        XCTAssertEqual(runs, [.keys([97, Keysyms.tab, 32])])
    }

    func testOpeningsSplitTheStepsAndTheirNumbersGoOn() throws {
        let parts = try LocalBatch.parse(
            #"[{"action":"key","key":"super+t"},{"action":"open","app":"TextEdit"},{"action":"type","text":"hi"},{"action":"click","says":"File"},{"action":"open","url":"https://example.com"}]"#)
        XCTAssertEqual(parts.count, 4)
        guard case .steps(let one, first: 1) = parts[0], case .steps(let two, first: 3) = parts[2] else {
            return XCTFail("\(parts)")
        }
        XCTAssertEqual([one.count, two.count], [1, 2])
        XCTAssertEqual(parts[1], .openApp("TextEdit"))
        XCTAssertEqual(parts[3], .openURL(URL(string: "https://example.com")!))
    }

    /// An address in a named browser is never taken for opening that app alone.
    func testAnAddressMayNameItsBrowser() throws {
        let parts = try LocalBatch.parse(#"[{"action":"open","url":"https://github.com","app":"Safari"}]"#)
        XCTAssertEqual(parts, [.openURL(URL(string: "https://github.com")!, in: "Safari")])
        XCTAssertEqual(LocalBatch.appToOpen(parts[0]), "Safari")
        XCTAssertNil(LocalBatch.appToFind(parts[0]))
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"open","url":"file:///etc/passwd","app":"Safari"}]"#))
    }

    /// The default "browser" may only hand addresses on, and never come to the front itself.
    func testWhereAnAddressEndsUp() {
        let router = "com.example.router", safari = "com.apple.Safari"
        func settles(_ app: String?, wasThere: Bool, changed: Bool = false) -> Double? {
            Browsers.settles(after: app, wasThere: wasThere, changed: changed, isHandler: app == router)
        }
        XCTAssertEqual(settles(safari, wasThere: false), 0.25)
        XCTAssertEqual(settles(safari, wasThere: true, changed: true), 0.5)
        // It may still be about to give way to another browser.
        XCTAssertEqual(settles(safari, wasThere: true), 3)
        // One that asks which browser to use stays in front.
        XCTAssertEqual(settles(router, wasThere: false), 1.5)
        XCTAssertNil(settles("com.apple.mail", wasThere: true))
        XCTAssertNil(settles(nil, wasThere: false))
        // Steps that follow go only where the address surely opened.
        XCTAssertTrue(Browsers.isSure(safari, wasThere: false, changed: false))
        XCTAssertTrue(Browsers.isSure(safari, wasThere: true, changed: true))
        XCTAssertFalse(Browsers.isSure(safari, wasThere: true, changed: false))
        XCTAssertFalse(Browsers.isSure(router, wasThere: false, changed: true))
    }

    /// A page may change its own title and address meanwhile.
    func testABrowserThatWasInFrontHasToShowTheSite() {
        let url = URL(string: "https://github.com/settings")!, was = ["7", "Mail", "https://mail.example/"]
        func opened(_ now: [String]) -> Bool { Browsers.opened(url, was: was, now: now) }
        XCTAssertTrue(opened(["7", "Settings", "https://www.github.com/settings/profile"]))
        XCTAssertFalse(opened(was))
        XCTAssertFalse(opened(["7", "Mail (1)", "https://mail.example/"]))
        XCTAssertFalse(opened(["7", "GitHub", "https://mail.example/github.com"]))
        XCTAssertTrue(opened(["8", "Settings", ""]))
        // Gone for a moment, or the site was there already and only its title changed.
        XCTAssertFalse(opened(["7", "", ""]))
        XCTAssertFalse(Browsers.opened(url, was: ["7", "GitHub", "https://github.com/"], now: ["7", "(1) GitHub", "https://github.com/"]))
        XCTAssertTrue(Browsers.opened(url, was: ["7", "GitHub", ""], now: ["7", "Settings", ""]))
    }

    func testTheWheelIsAStepOfItsOwn() throws {
        let parts = try LocalBatch.parse(#"[{"action":"key","key":"a"},{"action":"wheel","to":"top"}]"#)
        XCTAssertEqual(parts.last, .wheel(.top, by: nil, number: 2))
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"wheel","to":"left"}]"#))
    }

    func testTheWheelTakesAnAmount() throws {
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"wheel","to":"up","by":0.2}]"#), [.wheel(.up, by: 0.2, number: 1)])
        XCTAssertEqual(try LocalBatch.parse(#"[{"action":"wheel","to":"down","by":2}]"#), [.wheel(.down, by: 2, number: 1)])
        for bad in [#""to":"up","by":0"#, #""to":"up","by":-1"#, #""to":"up","by":11"#, #""to":"up","by":"2""#,
                    #""to":"up","by":true"#, #""to":"up","by":null"#, #""to":"top","by":1"#] {
            XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"wheel",\#(bad)}]"#), bad)
        }
    }

    func testTheTurnsAddUpToTheShareOfTheWindow() {
        func total(_ to: WheelMove, _ by: Double?) -> Int { to.turns(by: by, height: 1000).reduce(0) { $0 + Int($1) } }
        XCTAssertEqual(total(.down, nil), -667)
        XCTAssertEqual(total(.up, nil), 667)
        XCTAssertEqual(total(.up, 0.2), 200)
        XCTAssertEqual(total(.down, 2), -2000)
        XCTAssertEqual(total(.down, 0.5), -500)
        XCTAssertEqual(total(.top, nil), 600_000)
        XCTAssertEqual(total(.bottom, nil), -600_000)
        XCTAssertEqual(WheelMove.up.turns(by: 0.2, height: 3), [1])
        XCTAssertLessThanOrEqual(WheelMove.up.turns(by: 10, height: 1500).map { Int($0) }.max()!, 101)
    }

    func testWhatThisMacDoesNotTakeIsRefusedWhole() {
        for bad in [
            "{}", "[]", #"[{"action":"open"}]"#, #"[{"action":"open","url":"file:///etc/passwd"}]"#,
            #"[{"action":"click","x":1,"y":2}]"#, #"[{"action":"click","ref":2}]"#,
            #"[{"action":"key","key":"a"},{"action":"scroll","says":"File"}]"#,
        ] {
            XCTAssertThrowsError(try LocalBatch.parse(bad), bad)
        }
    }

    func testAnUncheckedSelectionStopsWhatWouldChangeText() throws {
        func stops(_ rest: String, single: Bool = false) throws -> Bool {
            let parts = try LocalBatch.parse(#"[{"action":"select","says":"budget"}"# + rest + "]")
            return LocalBatch.stopsAfterUnchecked(Array(parts.dropFirst()), single: single)
        }
        for step in [#"{"action":"key","key":"super+x"}"#, #"{"action":"key","key":"super+v"}"#,
                     #"{"action":"type","text":"a"}"#, #"{"action":"key","key":"Delete"}"#,
                     #"{"action":"key","key":"super+c"},{"action":"open","app":"Notes"},{"action":"key","key":"super+v"}"#] {
            XCTAssertTrue(try stops("," + step), step)
        }
        XCTAssertFalse(try stops(""))
        XCTAssertFalse(try stops(#",{"action":"key","key":"super+c"}"#))
        XCTAssertTrue(try stops("", single: true))
    }

    func testHidingAnApp() throws {
        let parts = try LocalBatch.parse(#"[{"action":"hide","app":"Slack"},{"action":"key","key":"super+t"}]"#)
        XCTAssertEqual(parts.first, .hideApp("Slack"))
        XCTAssertEqual(parts.count, 2)
        XCTAssertThrowsError(try LocalBatch.parse(#"[{"action":"hide"}]"#))
    }

    func testPlacementResolvesRunningThenInstalledWithoutBreakingTies() {
        let first = NamedApp(name: "Brindle", path: "first")
        let second = NamedApp(name: "Brindle", path: "second")
        XCTAssertEqual(AppNames.forPlacement("Brindle", running: [first], installed: [second]), .clear(first))
        XCTAssertEqual(AppNames.forPlacement("Brindle", running: [], installed: [second]), .clear(second))
        XCTAssertEqual(AppNames.forPlacement("Brindle", running: [first, second], installed: []), .near(["Brindle", "Brindle"]))
    }

    func testOnlyALoneClickOrAppGoesBySound() throws {
        func may(_ steps: String) throws -> Bool { LocalBatch.mayGoBySound(try LocalBatch.parse("[\(steps)]")) }
        let click = #"{"action":"click","says":"Rose"}"#
        let open = #"{"action":"open","app":"Botswana"}"#, hide = #"{"action":"hide","app":"Botswana"}"#
        let place = #"{"action":"place","to":"left-half"}"#
        XCTAssertTrue(try may("\(open),\(place)"))
        XCTAssertFalse(try may("\(open),\(place),\(click)"))
        for step in [click, open, hide] { XCTAssertTrue(try may(step), step) }
        for steps in ["\(open),\(click)", "\(hide),\(open)", "\(click),\(hide)", #"{"action":"open","url":"https://example.com"}"#,
                      #"{"action":"key","key":"super+q"}"#, #"{"action":"type","text":"a"}"#, #"{"action":"place","to":"left-half"}"#] {
            XCTAssertFalse(try may(steps), steps)
        }
    }
}
