// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
// wrangle: vendored into the VNCCore test target.
import VNCCore
import XCTest

/// Keysyms for what the phone's keyboard types (docs/plans/sandbox-workers.md Part 3 Phase 3.5):
/// Latin-1 is the keysym itself, anything above it is X's Unicode convention, and a composed
/// character is sent one scalar at a time so the desktop's own input method can rebuild it.
final class KeysymTests: XCTestCase {
    func testLatin1IsTheKeysymItself() {
        XCTAssertEqual(Keysyms.forCharacter("a"), 0x61)
        XCTAssertEqual(Keysyms.forCharacter("A"), 0x41)
        XCTAssertEqual(Keysyms.forCharacter("é"), 0xE9)
        XCTAssertEqual(Keysyms.forText("Hi!"), [0x48, 0x69, 0x21])
    }

    /// A control character has a keysym of its own (Return, Tab, BackSpace) and is never sent as
    /// itself: typing a string is not how those keys are pressed.
    func testAControlCharacterHasNoKeysym() {
        XCTAssertNil(Keysyms.forCharacter("\r"))
        XCTAssertNil(Keysyms.forCharacter("\u{7F}"))
        XCTAssertEqual(Keysyms.forText("a\rb"), [0x61, 0x62])
    }

    /// Outside Latin-1 the keysym is 0x01000000 plus the codepoint, which is what Xvnc maps back to
    /// the character: an emoji, a euro sign, a Cyrillic letter.
    func testOutsideLatin1IsXUnicodeConvention() {
        XCTAssertEqual(Keysyms.forCharacter("😀"), 0x0101_F600)
        XCTAssertEqual(Keysyms.forText("€"), [0x0100_20AC])
        XCTAssertEqual(Keysyms.unicode(0x20AC), 0x0100_20AC)
    }

    /// A composed character (one grapheme, two scalars) has no single keysym, so `forCharacter`
    /// has none and `forText` sends the base and the combining mark — the desktop composes them.
    func testAComposedCharacterIsSentOneScalarAtATime() {
        let composed = "e\u{301}"
        XCTAssertEqual(composed.count, 1, "the fixture must be one grapheme")
        XCTAssertNil(Keysyms.forCharacter(composed.first!))
        XCTAssertEqual(Keysyms.forText(composed), [0x65, 0x0100_0301])
    }

    /// A multi-scalar emoji is each of its scalars too: an X client gets the codepoints, not a
    /// truncated first one.
    func testASequenceEmojiSendsEveryScalar() {
        let family = "👨‍👩‍👧"
        XCTAssertEqual(
            Keysyms.forText(family),
            [0x0101_F468, 0x0100_200D, 0x0101_F469, 0x0100_200D, 0x0101_F467])
    }

    /// The key row's own keysyms are the standard X ones, and the function keys are consecutive.
    func testTheSpecialKeysAreTheirStandardKeysyms() {
        XCTAssertEqual(Keysyms.escape, 0xFF1B)
        XCTAssertEqual(Keysyms.tab, 0xFF09)
        XCTAssertEqual(Keysyms.return, 0xFF0D)
        XCTAssertEqual(Keysyms.backspace, 0xFF08)
        XCTAssertEqual(Keysyms.delete, 0xFFFF)
        XCTAssertEqual(Keysyms.left, 0xFF51)
        XCTAssertEqual(Keysyms.up, 0xFF52)
        XCTAssertEqual(Keysyms.right, 0xFF53)
        XCTAssertEqual(Keysyms.down, 0xFF54)
        XCTAssertEqual(Keysyms.control, 0xFFE3)
        XCTAssertEqual(Keysyms.alt, 0xFFE9)
        XCTAssertEqual(Keysyms.meta, 0xFFEB)
        XCTAssertEqual(Keysyms.shift, 0xFFE1)
        XCTAssertEqual(Keysyms.f1, 0xFFBE)
        XCTAssertEqual(Keysyms.f12, 0xFFC9)
    }
}
