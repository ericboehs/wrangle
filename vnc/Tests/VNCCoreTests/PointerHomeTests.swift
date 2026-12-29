import Foundation
import XCTest
@testable import VNCCore

final class PointerHomeTests: XCTestCase {
    private let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let left = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
    private let user = CGPoint(x: 700, y: 500)
    private let button = CGPoint(x: 100, y: 80)
    private let next = CGPoint(x: 300, y: 600)

    func testAnswerStartsANewPointerWatch() {
        XCTAssertTrue(PointerHome.still(user, sinceAnswer: user, movedTo: nil))
        let drift = CGPoint(x: 701, y: 500)
        XCTAssertFalse(PointerHome.still(drift, sinceAnswer: user, movedTo: nil))
        XCTAssertTrue(PointerHome.still(CGPoint(x: 100.5, y: 80), sinceAnswer: user, movedTo: button))
        XCTAssertFalse(PointerHome.still(user, sinceAnswer: user, movedTo: button))
    }

    func testGoesBackToWhereItWasBeforeTheFirstStep() {
        var home = PointerHome()
        XCTAssertNil(home.back(from: user, displays: [main]))
        home.put(button, now: user)
        home.put(button, now: button)
        home.put(next, now: button)
        XCTAssertEqual(home.back(from: next, displays: [main]), user)
        // macOS may round where it is.
        XCTAssertEqual(home.back(from: CGPoint(x: 301, y: 599.5), displays: [main]), user)
    }

    func testAMouseTheUserMovedIsLeftAlone() {
        var home = PointerHome()
        home.put(button, now: user)
        let his = CGPoint(x: 110, y: 80)
        XCTAssertFalse(home.movedByUser(button))
        XCTAssertTrue(home.movedByUser(his))
        XCTAssertNil(home.back(from: his, displays: [main]))
        // Back over the place it came from is his doing too, once it had arrived.
        XCTAssertTrue(home.movedByUser(user))
    }

    func testANewPlaceOfTheUsersIsTheOneToGoBackTo() {
        var home = PointerHome()
        home.put(button, now: user)
        let his = CGPoint(x: 900, y: 40)
        home.put(next, now: his)
        XCTAssertEqual(home.back(from: next, displays: [main]), his)
        home.taken(at: user)
        XCTAssertNil(home.back(from: user, displays: [main]))
        home.put(button, now: user)
        XCTAssertEqual(home.back(from: button, displays: [main]), user)
    }

    /// An event takes a moment: until then the mouse is where it was, which is nobody's doing.
    func testNotYetArrivedIsNotMovedByTheUser() {
        var home = PointerHome()
        home.put(button, now: user)
        XCTAssertFalse(home.movedByUser(user))
        XCTAssertTrue(home.underWay(user))
        home.put(button, now: user)
        XCTAssertEqual(home.back(from: button, displays: [main]), user)
        XCTAssertFalse(home.underWay(button))
    }

    func testOtherDisplays() {
        var home = PointerHome()
        let there = CGPoint(x: -1500, y: -150)
        home.put(button, now: there)
        XCTAssertEqual(home.back(from: button, displays: [main, left]), there)
        // Unplugged meanwhile.
        XCTAssertNil(home.back(from: button, displays: [main]))
        XCTAssertNil(home.back(from: button, displays: []))
    }

    func testAlreadyThere() {
        var home = PointerHome()
        home.put(user, now: user)
        XCTAssertNil(home.back(from: user, displays: [main]))
    }
}
