import Foundation
import XCTest

@testable import VNCCore

final class VNCCommandTests: XCTestCase {
    func testKeyCombosPressModifiersThenTheKey() throws {
        XCTAssertEqual(try VNCInput.parseKeyCombo("super+return"), [Keysyms.meta, Keysyms.return])
        XCTAssertEqual(
            try VNCInput.parseKeyCombo("ctrl+shift+t"), [Keysyms.control, Keysyms.shift, 0x74])
        XCTAssertEqual(try VNCInput.parseKeyCombo("alt+f4"), [Keysyms.alt, Keysyms.f1 + 3])
        XCTAssertEqual(try VNCInput.parseKeyCombo("Escape"), [Keysyms.escape])
        XCTAssertEqual(try VNCInput.parseKeyCombo("F5"), [Keysyms.f1 + 4])
        XCTAssertEqual(try VNCInput.parseKeyCombo("Tab"), [Keysyms.tab])
        XCTAssertEqual(try VNCInput.parseKeyCombo("Left"), [Keysyms.left])
        XCTAssertEqual(try VNCInput.parseKeyCombo("BackSpace"), [Keysyms.backspace])
        XCTAssertEqual(try VNCInput.parseKeyCombo("cmd+plus"), [Keysyms.meta, 0x2B])
    }

    func testBadKeyCombosAreUsageErrors() {
        XCTAssertThrowsError(try VNCInput.parseKeyCombo(""))
        XCTAssertThrowsError(try VNCInput.parseKeyCombo("ctrl+"))
        XCTAssertThrowsError(try VNCInput.parseKeyCombo("ctrl+shift"))
        XCTAssertThrowsError(try VNCInput.parseKeyCombo("t+return"), "t is not a modifier")
        XCTAssertThrowsError(try VNCInput.parseKeyCombo("ctrl+notakey"))
    }

    func testTextTypesPrintablesAndLiteralBackslashNAsReturn() throws {
        XCTAssertEqual(try VNCInput.parseTextKeysyms("Hi!"), [0x48, 0x69, 0x21])
        XCTAssertEqual(
            try VNCInput.parseTextKeysyms("echo a\\necho b"), [
                0x65, 0x63, 0x68, 0x6F, 0x20, 0x61, Keysyms.return,
                0x65, 0x63, 0x68, 0x6F, 0x20, 0x62
            ])
        XCTAssertEqual(try VNCInput.parseTextKeysyms("a\nb"), [0x61, Keysyms.return, 0x62])
        XCTAssertEqual(try VNCInput.parseTextKeysyms("a\\b"), [0x61, 0x5C, 0x62])
        XCTAssertThrowsError(try VNCInput.parseTextKeysyms("\u{1}"))
    }

    func testTypeSplitsTypableRunsFromPastedRuns() throws {
        XCTAssertEqual(try VNCInput.splitTypeText("Hi!"), [.keys([0x48, 0x69, 0x21])])
        XCTAssertEqual(
            try VNCInput.splitTypeText("test 🥚 é"),
            [.keys([0x74, 0x65, 0x73, 0x74, 0x20]), .paste("🥚"), .keys([0x20, 0xE9])])
        XCTAssertEqual(
            try VNCInput.splitTypeText("a\nb"), [.keys([0x61, Keysyms.return, 0x62])])
        XCTAssertEqual(
            try VNCInput.splitTypeText("👨‍👩‍👧!"), [.paste("👨‍👩‍👧"), .keys([0x21])])
        XCTAssertEqual(
            try VNCInput.splitTypeText("ok ✓ and €5"),
            [.keys([0x6F, 0x6B, 0x20]), .paste("✓"), .keys([0x20, 0x61, 0x6E, 0x64, 0x20]), .paste("€"), .keys([0x35])])
        XCTAssertThrowsError(try VNCInput.splitTypeText("a\u{1}b"))
    }

    func testPasteForcesTheWholeTextIntoOnePasteRun() throws {
        XCTAssertEqual(try VNCInput.splitTypeText("plain ascii\n", paste: true), [.paste("plain ascii\n")])
        XCTAssertEqual(try VNCInput.splitTypeText("", paste: true), [])
        XCTAssertEqual(try VNCInput.splitTypeText("", paste: false), [])
    }

    func testScrollButtonsMapDirectionAndCount() {
        XCTAssertEqual(VNCInput.scrollButtons(dy: 1, dx: 0), [16], "positive dy is down")
        XCTAssertEqual(VNCInput.scrollButtons(dy: -2, dx: 0), [8, 8])
        XCTAssertEqual(VNCInput.scrollButtons(dy: 0, dx: 1), [64], "positive dx is right")
        XCTAssertEqual(VNCInput.scrollButtons(dy: 0, dx: -1), [32])
        XCTAssertEqual(VNCInput.scrollButtons(dy: 1, dx: -1), [16, 32])
        XCTAssertEqual(VNCInput.scrollButtons(dy: 0, dx: 0), [])
    }

    func testButtonNames() throws {
        XCTAssertEqual(try VNCInput.button(named: "left"), 1)
        XCTAssertEqual(try VNCInput.button(named: "middle"), 2)
        XCTAssertEqual(try VNCInput.button(named: "right"), 4)
        XCTAssertThrowsError(try VNCInput.button(named: "back"))
    }

    func testArgumentValidation() {
        XCTAssertEqual(VNCRegion(parsing: "10,20,30,40"), VNCRegion(x: 10, y: 20, width: 30, height: 40))
        XCTAssertNil(VNCRegion(parsing: "10,20,30"))
        XCTAssertNil(VNCRegion(parsing: "a,b,c,d"))
        XCTAssertEqual(VNCEndpoint(parsing: "127.0.0.1:5912")?.host, "127.0.0.1")
        XCTAssertEqual(VNCEndpoint(parsing: "127.0.0.1:5912")?.port, 5912)
        XCTAssertEqual(VNCEndpoint(parsing: "[::1]:5900")?.host, "::1")
        XCTAssertNil(VNCEndpoint(parsing: "no-port"))
        XCTAssertNil(VNCEndpoint(parsing: "host:0"))
        XCTAssertNil(VNCEndpoint(parsing: "host:99999"))
        XCTAssertTrue(VNCInput.pointInBounds(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertTrue(VNCInput.pointInBounds(x: 1919, y: 1079, width: 1920, height: 1080))
        XCTAssertFalse(VNCInput.pointInBounds(x: -1, y: 0, width: 1920, height: 1080))
        XCTAssertFalse(VNCInput.pointInBounds(x: 1920, y: 0, width: 1920, height: 1080))
        XCTAssertFalse(VNCInput.pointInBounds(x: 0, y: 1080, width: 1920, height: 1080))
        XCTAssertTrue(VNCInput.regionInBounds(VNCRegion(x: 0, y: 0, width: 1920, height: 1080), width: 1920, height: 1080))
        XCTAssertFalse(VNCInput.regionInBounds(VNCRegion(x: 1, y: 0, width: 1920, height: 1080), width: 1920, height: 1080))
        XCTAssertFalse(VNCInput.regionInBounds(VNCRegion(x: 0, y: 0, width: 0, height: 10), width: 1920, height: 1080))
        XCTAssertThrowsError(try VNCInput.parseInt("12x", name: "X"))
    }

    func testRegionCropCopiesTheRequestedPixels() {
        var screen = Framebuffer(width: 6, height: 4)
        for y in 0..<4 {
            for x in 0..<6 { screen.set(x: x, y: y, color: UInt32(y * 16 + x)) }
        }
        let region = VNCRegion(x: 2, y: 1, width: 3, height: 2)
        let rect = region.rect(width: screen.width, height: screen.height)!
        let crop = screen.cropped(to: rect)
        XCTAssertEqual(crop.width, 3)
        XCTAssertEqual(crop.height, 2)
        XCTAssertEqual(crop.pixel(x: 0, y: 0), 0xFF00_0012)
        XCTAssertEqual(crop.pixel(x: 2, y: 1), 0xFF00_0024)
        XCTAssertEqual(crop.pixels.count, 6)
    }

    func testParserAcceptsBooleanFlagsLikeObserve() throws {
        let parsed = try VNCCommandParser.parse(
            ["--ref", "7", "--observe", "--shot", "/tmp/a.png"], valueFlags: ["--ref", "--shot"],
            boolFlags: ["--observe"], command: "click")
        XCTAssertEqual(parsed.positionals, [])
        XCTAssertEqual(parsed.options["--ref"], "7")
        XCTAssertEqual(parsed.options["--shot"], "/tmp/a.png")
        XCTAssertEqual(parsed.options["--observe"], "true")
        XCTAssertThrowsError(
            try VNCCommandParser.parse(["--observe=1"], valueFlags: [], boolFlags: ["--observe"], command: "click"))
        XCTAssertThrowsError(
            try VNCCommandParser.parse(["--observe"], valueFlags: [], boolFlags: [], command: "click"))
    }

    func testAsciiOnlyPastesAccentedLetters() throws {
        XCTAssertEqual(
            try VNCInput.splitTypeText("aé", asciiOnly: true), [.keys([0x61]), .paste("é")])
        XCTAssertEqual(try VNCInput.splitTypeText("aé"), [.keys([0x61, 0xE9])], "macOS types Latin-1")
    }

    func testCapitalsAndShiftedSymbolsNeedShift() {
        for character in "AZ~!@#$%^&*()_+{}|:\"<>?".unicodeScalars {
            XCTAssertTrue(VNCInput.needsShift(character.value), String(character))
        }
        for character in "az09 `-=[]\\;',./".unicodeScalars {
            XCTAssertFalse(VNCInput.needsShift(character.value), String(character))
        }
        XCTAssertFalse(VNCInput.needsShift(Keysyms.return))
        XCTAssertFalse(VNCInput.needsShift(0xE9))
    }
}
