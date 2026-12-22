import Foundation
import XCTest

@testable import VNCCore

final class GrounderTests: XCTestCase {
    func testHoloPromptMatchesTheBenchmarkTemplate() {
        let prompt = Grounder.prompt(for: "the Calculator icon in the Dock")
        XCTAssertTrue(prompt.hasPrefix("Localize an element on the GUI image according to the provided target and output a click position. \n"))
        XCTAssertTrue(prompt.contains(" * You must output a valid JSON following the format: \(Grounder.schema) \n"))
        XCTAssertTrue(prompt.hasSuffix(" Your target is: \n the Calculator icon in the Dock"))
        XCTAssertTrue(Grounder.schema.contains(#""maximum":1000"#))
    }

    func testParsesTheModelPointFormats() {
        XCTAssertEqual(Grounder.parsePoint("(512, 230)"), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint("[512,230]"), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint("x=512 y=230"), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint("y=230, x=512"), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint(#"{"point_2d":[512,230]}"#), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint(#"{"point": [512, 230]}"#), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint("click(x, y)").map { _ in true } ?? false, false, "letters are not a point")
        XCTAssertEqual(Grounder.parsePoint("click(512, 230)"), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint("CLICK ( 12.5 , 999 )"), GroundPoint(x: 12.5, y: 999))
        XCTAssertEqual(Grounder.parsePoint(#"{"x": 512, "y": 230}"#), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint("512 230"), GroundPoint(x: 512, y: 230))
        XCTAssertEqual(Grounder.parsePoint("point_2d: [0, 1000]"), GroundPoint(x: 0, y: 1000))
    }

    func testRejectsPointsOutsideTheZeroToThousandGrid() {
        XCTAssertNil(Grounder.parsePoint("(1001, 230)"))
        XCTAssertNil(Grounder.parsePoint("[512, -1]"))
        XCTAssertNil(Grounder.parsePoint("x=1200 y=50"))
        XCTAssertNil(Grounder.parsePoint(#"{"x":512,"y":2300}"#))
        XCTAssertNil(Grounder.parsePoint(#"{"point_2d":[1200,50]}"#))
        XCTAssertNil(Grounder.parsePoint("click(512, 1001)"))
    }

    func testRejectsTextWithNoPoint() {
        XCTAssertNil(Grounder.parsePoint(""))
        XCTAssertNil(Grounder.parsePoint("I cannot find that element."))
        XCTAssertNil(Grounder.parsePoint("no coordinates here"))
        XCTAssertNil(Grounder.parsePoint("x=512 only"))
    }

    func testMapsTheGridToFramebufferPixels() {
        let centre = Grounder.pixelPoint(GroundPoint(x: 500, y: 500), width: 1280, height: 800)
        XCTAssertEqual(centre?.x, 640)
        XCTAssertEqual(centre?.y, 400)
        let point = Grounder.pixelPoint(GroundPoint(x: 512, y: 230), width: 1000, height: 1000)
        XCTAssertEqual(point?.x, 512)
        XCTAssertEqual(point?.y, 230)
        let edge = Grounder.pixelPoint(GroundPoint(x: 1000, y: 1000), width: 1920, height: 1080)
        XCTAssertEqual(edge?.x, 1919, "1000 clamps to the last pixel")
        XCTAssertEqual(edge?.y, 1079)
        XCTAssertNil(Grounder.pixelPoint(GroundPoint(x: 10, y: 10), width: 0, height: 10))
        XCTAssertNil(Grounder.pixelPoint(GroundPoint(x: 1001, y: 10), width: 100, height: 100))
    }

    func testCropIsAboutAQuarterOfTheWidthAndStaysInBounds() {
        XCTAssertEqual(
            Grounder.cropRect(pointX: 640, pointY: 400, width: 1280, height: 800),
            Framebuffer.Rect(x: 480, y: 240, width: 320, height: 320))
        XCTAssertEqual(
            Grounder.cropRect(pointX: 10, pointY: 10, width: 1280, height: 800),
            Framebuffer.Rect(x: 0, y: 0, width: 320, height: 320))
        XCTAssertEqual(
            Grounder.cropRect(pointX: 1270, pointY: 790, width: 1280, height: 800),
            Framebuffer.Rect(x: 960, y: 480, width: 320, height: 320))
        XCTAssertNil(Grounder.cropRect(pointX: 0, pointY: 0, width: 0, height: 10))
    }

    func testRequestBodyCarriesTheModelPromptAndOptions() throws {
        let data = Grounder.requestBody(
            model: "mlx-community/Holo-3.1-4B-4bit", prompt: "find it",
            imageDataURL: "data:image/jpeg;base64,AAAA")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "mlx-community/Holo-3.1-4B-4bit")
        XCTAssertEqual(json["temperature"] as? Int, 0)
        XCTAssertEqual(json["max_tokens"] as? Int, 32)
        let kwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(kwargs["enable_thinking"] as? Bool, false)
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content[1]["text"] as? String, "find it")
        let image = try XCTUnwrap(content[0]["image_url"] as? [String: Any])
        XCTAssertEqual(image["url"] as? String, "data:image/jpeg;base64,AAAA")
    }

    func testWidthOverrideIsClampedAndNeverUpscales() {
        XCTAssertEqual(Grounder.defaultWidth, 1280)
        XCTAssertTrue(Grounder.isValidWidth(320))
        XCTAssertTrue(Grounder.isValidWidth(4096))
        XCTAssertFalse(Grounder.isValidWidth(319))
        XCTAssertFalse(Grounder.isValidWidth(4097))
        XCTAssertEqual(Grounder.effectiveWidth(configured: nil, nativeWidth: 3200), 1280)
        XCTAssertEqual(Grounder.effectiveWidth(configured: 640, nativeWidth: 3200), 640)
        XCTAssertEqual(Grounder.effectiveWidth(configured: 1280, nativeWidth: 1024), 1024, "never upscale")
        XCTAssertEqual(
            Grounder.effectiveWidth(
                configured: nil, nativeWidth: 3200, fallback: Grounder.defaultEscalateWidth), 1600,
            "the escalation model defaults to 1600 px")
        XCTAssertEqual(
            Grounder.effectiveWidth(
                configured: nil, nativeWidth: 1920, fallback: Grounder.defaultEscalateWidth), 1600)
        XCTAssertEqual(Grounder.effectiveWidth(configured: 4096, nativeWidth: 3200), 3200)
    }

    func testShortModelNameForThePointLine() {
        XCTAssertEqual(Grounder.shortModelName("mlx-community/Holo-3.1-4B-4bit"), "holo-3.1-4b")
        XCTAssertEqual(Grounder.shortModelName("mlx-community/Holo4-35B-A3B-4bit"), "holo4-35b")
        XCTAssertEqual(Grounder.defaultEscalateModel, "mlx-community/Holo4-35B-A3B-4bit")
    }

    func testFormatsModelCoordinates() {
        XCTAssertEqual(Grounder.formatCoordinate(512), "512")
        XCTAssertEqual(Grounder.formatCoordinate(12.5), "12.5")
        XCTAssertEqual(Grounder.formatCoordinate(0), "0")
    }

    func testTheCloseUpIsAQuarterOfTheScreenAndStaysOnIt() throws {
        let middle = try XCTUnwrap(Grounder.closeUpRect(pointX: 960, pointY: 540, width: 1920, height: 1080))
        XCTAssertEqual([middle.x, middle.y, middle.width, middle.height], [720, 405, 480, 270])
        let corner = try XCTUnwrap(Grounder.closeUpRect(pointX: 1919, pointY: 0, width: 1920, height: 1080))
        XCTAssertEqual([corner.x, corner.y], [1440, 0])
        XCTAssertNil(Grounder.closeUpRect(pointX: 0, pointY: 0, width: 3, height: 3))
    }
}
