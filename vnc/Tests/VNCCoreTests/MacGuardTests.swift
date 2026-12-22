import XCTest

@testable import VNCCore

final class MacGuardTests: XCTestCase {
    let refused = try! NSRegularExpression(pattern: #"(?i)\b(?:delete|send|ok|archive)\b"#)

    func testReturnAndSpaceReadWhatHasTheKeyboard() {
        XCTAssertNotNil(FocusGuard.refusal(.press, role: "AXButton", texts: ["Send"], refused: refused))
        XCTAssertNotNil(FocusGuard.refusal(.press, role: "AXMenuItem", texts: ["", "Archive"], refused: refused))
        XCTAssertNil(FocusGuard.refusal(.press, role: "AXButton", texts: ["Sender"], refused: refused))
        XCTAssertNil(FocusGuard.refusal(.press, role: "AXTextArea", texts: ["Body"], refused: refused))
    }

    func testDeleteAndTextNeedATextField() {
        for input in [FocusGuard.Input.erase, .type] {
            XCTAssertNotNil(FocusGuard.refusal(input, role: "AXTable", texts: [], refused: refused))
            XCTAssertNotNil(FocusGuard.refusal(input, role: "AXWebArea", texts: [], refused: refused))
            XCTAssertNil(FocusGuard.refusal(input, role: "AXTextField", texts: ["To"], refused: refused))
            XCTAssertNil(FocusGuard.refusal(input, role: "AXTextArea", texts: [], refused: refused))
        }
    }

    func testNothingReadableRefuses() {
        for input in [FocusGuard.Input.press, .erase, .type] {
            XCTAssertNotNil(FocusGuard.refusal(input, role: nil, texts: [], refused: refused))
        }
    }

    func testHeldInputIsLetGoInReverse() {
        var held = HeldInput()
        held.key(59, down: true)
        held.key(55, down: true)
        held.key(36, down: true)
        held.key(36, down: false)
        held.mouse(1, down: true)
        XCTAssertEqual(held.releases, [55, 59])
        XCTAssertEqual(held.button, 1)
        held.mouse(1, down: false)
        held.key(55, down: false)
        XCTAssertEqual(held.releases, [59])
        XCTAssertNil(held.button)
    }

    func testFrontNameCarriesTheBundle() {
        XCTAssertEqual(frontDescription(name: "Systemeinstellungen", bundle: "com.apple.systempreferences"),
                       "Systemeinstellungen\ncom.apple.systempreferences")
        XCTAssertEqual(frontDescription(name: "x", bundle: nil), "x\n")
    }
}
