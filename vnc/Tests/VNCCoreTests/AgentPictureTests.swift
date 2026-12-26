import XCTest
@testable import VNCCore

final class AgentPictureTests: XCTestCase {
    private let screen = CGRect(x: -1440, y: 0, width: 1440, height: 2560)
    private let front = CGRect(x: -1200, y: 150, width: 800, height: 500)
    private let menu = CGRect(x: -500, y: 300, width: 200, height: 400)

    func testSearchIncludesOtherWindowsAndBarForAmbiguity() {
        let behind = front.offsetBy(dx: -300, dy: 600)
        let area = AgentPicture.search(display: screen, windows: [front, behind], menus: [], bar: 24)
        XCTAssertEqual(area, CGRect(x: -1440, y: 0, width: 1440, height: 1250))
        XCTAssertEqual(AgentPicture.search(display: screen, windows: [], menus: [], bar: 24), screen)
    }

    func testRereadCoversEveryChangeAndDoesNotCutLines() {
        let first = Framebuffer(width: 32, height: 100)
        var next = first
        next.set(x: 31, y: 50, color: 1)
        let lines = [OCRLine(text: "Delete", confidence: 1, x: 2, y: 36, w: 20, h: 10)]
        XCTAssertEqual(AgentPicture.changedBand(first, next, lines: lines, margin: 10),
                       .init(x: 0, y: 36, width: 32, height: 25))
        next.set(x: 1, y: 99, color: 1)
        XCTAssertNil(AgentPicture.changedBand(first, next, lines: lines, margin: 10))
        XCTAssertNil(AgentPicture.changedBand(first, Framebuffer(width: 33, height: 100), lines: lines, margin: 10))
    }

    func testModelSeesTheFrontWindowAndProtrudingMenu() {
        XCTAssertEqual(AgentPicture.result(display: screen, front: front, menus: [menu]), front.union(menu))
        XCTAssertEqual(AgentPicture.result(display: screen, front: nil, menus: []), screen)
    }

    func testMenuSearchNeverIncludesDocumentInstead() {
        let area = AgentPicture.search(display: screen, windows: [front], menus: [menu], bar: 24)
        XCTAssertEqual(area, menu)
        XCTAssertEqual(OpenMenu.area(menu, display: area, scale: 2), .init(x: 0, y: 0, width: 400, height: 800))
    }
}
