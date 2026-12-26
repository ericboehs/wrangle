import Foundation
import XCTest
@testable import VNCCore

final class AgentPointerTests: XCTestCase {
    private var path = ""
    private var reader: Int32 = -1

    override func setUp() {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("pointer-\(UUID().uuidString)").path
        XCTAssertEqual(mkfifo(path, 0o600), 0)
        reader = open(path, O_RDONLY | O_NONBLOCK)
    }

    override func tearDown() {
        if reader >= 0 { close(reader) }
        unlink(path)
    }

    private func pointer(_ extra: [String: String] = [:]) -> AgentPointer {
        AgentPointer(environment: ["WRANGLE_OVERLAY_FIFO": path].merging(extra) { $1 })
    }

    private func told() -> String {
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = read(reader, &buffer, buffer.count)
        return String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
    }

    func testTellsTheOverlayOneLinePerEvent() {
        XCTAssertTrue(pointer().move(to: CGPoint(x: 10.4, y: -20.6)))
        pointer().click(at: CGPoint(x: 10, y: 21))
        pointer().scroll(up: false)
        pointer().keys("a\nclick 1 1")
        XCTAssertEqual(told(), "move 10 -21 0\nclick 10 21\nscroll down\nkeys a click 1 1\n")
    }

    func testAPressWithoutTheMouseIsOneLineAndTurnedOffWithThePointer() {
        pointer().press(at: CGPoint(x: 10.4, y: 20.6))
        pointer(["WRANGLE_POINTER_WARP": "1"]).press(at: CGPoint(x: 1, y: 2))
        pointer(["WRANGLE_SHOW_POINTER": "0"]).press(at: .zero)
        XCTAssertEqual(told(), "press 10 21\nclick 1 2\n")
    }

    func testTheMacCursorIsHiddenOnlyWhileABluePointerCanShow() {
        XCTAssertTrue(pointer().leads)
        XCTAssertEqual(pointer().shown, 5, accuracy: 0.001)
        pointer().rest()
        XCTAssertEqual(told(), "rest\n")
        for off in ["WRANGLE_SHOW_POINTER": "0", "WRANGLE_POINTER_WARP": "1"] {
            XCTAssertFalse(pointer([off.key: off.value]).leads)
            pointer([off.key: off.value]).rest()
        }
        XCTAssertEqual(told(), "")
        close(reader)
        reader = -1
        XCTAssertFalse(pointer().leads)
    }

    func testTurnedOffNothingIsSentAndNothingWaits() {
        let off = pointer(["WRANGLE_SHOW_POINTER": "0", "WRANGLE_OVERLAY_STARTING": "1"])
        XCTAssertFalse(off.move(to: .zero))
        off.keys("x")
        XCTAssertFalse(off.ready)
        XCTAssertEqual(off.patience, 0)
        XCTAssertEqual(told(), "")
    }

    func testTheGlideTakesTheTimeTheUserSet() {
        XCTAssertEqual(pointer().milliseconds, 0)
        XCTAssertEqual(pointer(["WRANGLE_POINTER_MS": "120"]).milliseconds, 120)
        XCTAssertEqual(pointer(["WRANGLE_POINTER_MS": "fast"]).milliseconds, 0)
        XCTAssertEqual(pointer(["WRANGLE_POINTER_MS": "-5"]).milliseconds, 0)
        XCTAssertEqual(pointer(["WRANGLE_POINTER_MS": "99999"]).milliseconds, 2000)
        XCTAssertFalse(pointer(["WRANGLE_POINTER_WARP": "1"]).move(to: .zero))
    }

    func testWithoutAnOverlayNoClickWaits() {
        close(reader)
        reader = -1
        XCTAssertFalse(pointer().ready)
        XCTAssertFalse(pointer().move(to: .zero))
        XCTAssertEqual(pointer().patience, 0)
        XCTAssertEqual(pointer(["WRANGLE_OVERLAY_STARTING": "1"]).patience, 0.3)
    }

    func testAnythingButTheUsersOwnFifoIsLeftAlone() throws {
        let file = path + ".file", link = path + ".link"
        try Data().write(to: URL(fileURLWithPath: file))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        defer { unlink(file); unlink(link) }
        for other in [file, link] {
            XCTAssertFalse(pointer(["WRANGLE_OVERLAY_FIFO": other]).move(to: .zero))
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file)), Data())
        XCTAssertEqual(told(), "")
    }

    func testTypedTextShowsUnlessTheFieldIsSecret() {
        XCTAssertEqual(AgentPointer.caption(typed: "hello there", secret: false), "⌨ hello there")
        XCTAssertEqual(AgentPointer.caption(typed: "hunter2", secret: true), "typed 7 chars")
    }

    /// A Tab may lead into a password field, which is only known once the text is there.
    func testNothingAfterATabOrReturnShows() {
        XCTAssertEqual(AgentPointer.caption(typed: "eric\thunter2", secret: false), "⌨ eric…")
        XCTAssertEqual(AgentPointer.caption(typed: "eric\nhunter2", secret: false), "⌨ eric…")
        XCTAssertEqual(AgentPointer.caption(typed: "\thunter2", secret: false), "typed 8 chars")
    }

    func testKeysReadAsAMacWritesThem() {
        let t = UInt32(0x74)
        XCTAssertEqual(AgentPointer.caption(key: [Keysyms.meta, t], secret: true), "⌘T")
        XCTAssertEqual(AgentPointer.caption(key: [Keysyms.meta, Keysyms.shift, t], secret: false), "⇧⌘T")
        XCTAssertEqual(AgentPointer.caption(key: [Keysyms.return], secret: true), "⏎ Return")
        XCTAssertEqual(AgentPointer.caption(key: [Keysyms.meta, Keysyms.left], secret: false), "⌘←")
        XCTAssertEqual(AgentPointer.caption(key: [Keysyms.down], secret: false), "↓")
        XCTAssertEqual(AgentPointer.caption(key: [Keysyms.f1 + 4], secret: false), "F5")
        XCTAssertEqual(AgentPointer.caption(key: [t], secret: false), "t")
        XCTAssertEqual(AgentPointer.caption(key: [t], secret: true), "typed 1 chars")
        XCTAssertEqual(AgentPointer.caption(key: [Keysyms.shift, t], secret: true), "typed 1 chars")
    }

    func testAFieldNamedLikeAPasswordIsSecret() {
        XCTAssertTrue(AgentPointer.namesSecret(["", "Your Password"]))
        for name in ["PIN", "Enter PIN code", "CVV", "cvc", "Verification code", "Security code", "one-time code", "API key",
                     "apiKey", "api_key", "Card number", "card-number", "Recovery phrase", "Seed phrase", "newPassword",
                     "pincode", "cardnumber", "Account number", "6-digit code", "Enter code",
                     "cc-number", "cc-csc", "cc-exp", "Expiration date", "MM / YY", "Digit 1"] {
            XCTAssertTrue(AgentPointer.namesSecret([name]), name)
        }
        for name in ["Search", "Message", "Pinned notes", "Shipping address", "Spinner", "Code review", "Keyboard", "Subject", "Digital", "Access"] {
            XCTAssertFalse(AgentPointer.namesSecret([name]), name)
        }
    }

    func testOnlyTheOverlayItselfIsLookedThrough() {
        XCTAssertTrue(AgentPointer.isOverlay(owner: "overlay-0123456789abcdef", layer: 1000))
        XCTAssertFalse(AgentPointer.isOverlay(owner: "overlay-0123456789abcdef", layer: 0))
        XCTAssertFalse(AgentPointer.isOverlay(owner: "Safari", layer: 1000))
        XCTAssertFalse(AgentPointer.isOverlay(owner: nil, layer: 1000))
    }
}
