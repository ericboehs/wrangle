// Vendored from botsun ios/Packages/BotsunVNC @ 316b457e; local changes are marked "wrangle:".
// wrangle: vendored into the VNCCore test target.
import XCTest

@testable import VNCCore

/// One of the Mac's displays as a crop of Screen Sharing's combined framebuffer
/// (docs/plans/mac-screen.md).
final class DisplayCropTests: XCTestCase {
    // e14-like: a 2880x1800 laptop at the left, a 3840x2160 screen to its right, top-aligned.
    let laptop = DisplayCrop.Display(id: 1, x: 0, y: 0, width: 2880, height: 1800, main: true)
    let wide = DisplayCrop.Display(id: 2, x: 2880, y: 0, width: 3840, height: 2160)

    func testPixelsMatchingTheDisplaysCropAsIs() {
        let all = [laptop, wide]
        XCTAssertEqual(
            DisplayCrop.rect(for: laptop, among: all, width: 6720, height: 2160),
            Framebuffer.Rect(x: 0, y: 0, width: 2880, height: 1800))
        XCTAssertEqual(
            DisplayCrop.rect(for: wide, among: all, width: 6720, height: 2160),
            Framebuffer.Rect(x: 2880, y: 0, width: 3840, height: 2160))
    }

    func testAPointsFramebufferIsScaled() {
        // Screen Sharing sending points (half the pixels): every rect halves.
        let all = [laptop, wide]
        XCTAssertEqual(
            DisplayCrop.rect(for: wide, among: all, width: 3360, height: 1080),
            Framebuffer.Rect(x: 1440, y: 0, width: 1920, height: 1080))
    }

    func testOffsetOriginsAreRelativeToTheBoundingBox() {
        let left = DisplayCrop.Display(id: 3, x: -100, y: 50, width: 100, height: 100)
        let right = DisplayCrop.Display(id: 4, x: 0, y: 0, width: 200, height: 200, main: true)
        XCTAssertEqual(
            DisplayCrop.rect(for: left, among: [left, right], width: 300, height: 200),
            Framebuffer.Rect(x: 0, y: 50, width: 100, height: 100))
    }

    func testNothingToCrop() {
        XCTAssertNil(DisplayCrop.rect(for: laptop, among: [], width: 100, height: 100))
        XCTAssertNil(DisplayCrop.rect(for: laptop, among: [laptop], width: 0, height: 100))
        let empty = DisplayCrop.Display(id: 9, x: 0, y: 0, width: 0, height: 10)
        XCTAssertNil(DisplayCrop.rect(for: empty, among: [laptop, empty], width: 100, height: 100))
    }

    func testCroppedCopiesThePixels() {
        var screen = Framebuffer(width: 4, height: 3)
        for y in 0..<3 {
            for x in 0..<4 { screen.set(x: x, y: y, color: UInt32(y * 10 + x)) }
        }
        let crop = screen.cropped(to: Framebuffer.Rect(x: 1, y: 1, width: 2, height: 2))
        XCTAssertEqual(crop.width, 2)
        XCTAssertEqual(crop.height, 2)
        XCTAssertEqual(crop.pixel(x: 0, y: 0), 0xFF00_0000 | 11)
        XCTAssertEqual(crop.pixel(x: 1, y: 1), 0xFF00_0000 | 22)
        XCTAssertEqual(screen.cropped(to: Framebuffer.Rect(x: 3, y: 2, width: 5, height: 5)).width, 1, "clipped")
        XCTAssertEqual(screen.cropped(to: Framebuffer.Rect(x: 9, y: 9, width: 1, height: 1)).width, 0)
    }

    /// A DisplayInfo2 payload (its two-byte length first) holding `displays`, laid out as version 5.
    static func displayInfo2(_ displays: [(id: Int, x: Int, y: Int, w: Int, h: Int)]) -> Data {
        var body = [UInt8](repeating: 0, count: 20 + displays.count * 56)
        body[0] = 0
        body[1] = 5 // version
        body[18] = UInt8(displays.count >> 8)
        body[19] = UInt8(displays.count & 0xFF)
        func put16(_ value: Int, _ at: Int) {
            body[at] = UInt8(value >> 8 & 0xFF)
            body[at + 1] = UInt8(value & 0xFF)
        }
        for (index, display) in displays.enumerated() {
            let record = 20 + index * 56
            put16(display.id >> 16, record + 16)
            put16(display.id & 0xFFFF, record + 18)
            put16(display.y, record + 28)
            put16(display.x, record + 30)
            put16(display.y + display.h, record + 32)
            put16(display.x + display.w, record + 34)
        }
        return Data([UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body)
    }

    func testTheMacsDisplayInfo2IsRead() {
        let layout = DisplayCrop.parseDisplayInfo2(
            Self.displayInfo2([(id: 3, x: 3840, y: 0, w: 2880, h: 5120), (id: 4, x: 0, y: 351, w: 3840, h: 2160)]))
        XCTAssertEqual(
            layout,
            [
                DisplayCrop.Display(id: 3, x: 3840, y: 0, width: 2880, height: 5120),
                DisplayCrop.Display(id: 4, x: 0, y: 351, width: 3840, height: 2160)
            ])
        XCTAssertEqual(DisplayCrop.parseDisplayInfo2(Data([0, 4, 0, 5, 0, 0])), [], "too short")
    }

    /// The Mac's layout wins over the host's guess (the host put the shorter display 702 down, the
    /// Mac had it at 351: Eric, build 1415), by id, else by a size only one display has.
    func testTheMacsLayoutWinsOverTheHostsRects() {
        let tall = DisplayCrop.Display(id: 3, x: 3840, y: 0, width: 2880, height: 5120, main: true)
        let short = DisplayCrop.Display(id: 4, x: 0, y: 702, width: 3840, height: 2160)
        let mac = [DisplayCrop.Display(id: 4, x: 0, y: 351, width: 3840, height: 2160)]
        let byId = DisplayCrop.rect(for: short, among: [tall, short], layout: mac, width: 6720, height: 5120)
        XCTAssertEqual(byId, Framebuffer.Rect(x: 0, y: 351, width: 3840, height: 2160))
        let other = [DisplayCrop.Display(id: 77, x: 0, y: 351, width: 3840, height: 2160)]
        let bySize = DisplayCrop.rect(for: short, among: [tall, short], layout: other, width: 6720, height: 5120)
        XCTAssertEqual(bySize, Framebuffer.Rect(x: 0, y: 351, width: 3840, height: 2160))
        let none = DisplayCrop.rect(for: short, among: [tall, short], layout: [], width: 6720, height: 5120)
        XCTAssertEqual(none, Framebuffer.Rect(x: 0, y: 702, width: 3840, height: 2160), "the host's rects otherwise")
    }

    /// e14's arrangement in small: a 4x10 tall display at the right, a 6x4 one at the left whose
    /// pixels start 2 rows down, while the host's points put it 4 down (Eric, build 1417).
    func testACropMovesToWhereItsDisplaysPixelsAre() {
        var screen = Framebuffer(width: 10, height: 10)
        for y in 0..<10 { for x in 6..<10 { screen.set(x: x, y: y, color: 0x0000_00FF) } }
        for y in 2..<6 { for x in 0..<6 { screen.set(x: x, y: y, color: 0x0000_FF00) } }
        let guess = Framebuffer.Rect(x: 0, y: 4, width: 6, height: 4)
        XCTAssertEqual(DisplayCrop.settled(guess, in: screen).y, 2)
        // A dark top row leaves play: the host's y stays when it holds every lit row.
        for x in 0..<6 { screen.set(x: x, y: 2, color: 0) }
        XCTAssertEqual(DisplayCrop.settled(Framebuffer.Rect(x: 0, y: 2, width: 6, height: 4), in: screen).y, 2)
        // A column another display shares spans more than one display: kept as it is.
        for x in 0..<6 { screen.set(x: x, y: 9, color: 0x00FF_0000) }
        XCTAssertEqual(DisplayCrop.settled(guess, in: screen).y, 4)
        // All black (before the first picture): kept.
        XCTAssertEqual(DisplayCrop.settled(guess, in: Framebuffer(width: 10, height: 10)).y, 4)
    }
}
