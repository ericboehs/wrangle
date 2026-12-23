import XCTest

@testable import VNCCore

final class AppNamesTests: XCTestCase {
    private let apps = ["TextEdit", "FaceTime", "Visual Studio Code", "iTerm", "Notes", "QuickTime Player"]
        .map { NamedApp(name: $0, path: "/Applications/\($0).app") }

    private func match(_ asked: String) throws -> String? { try AppNames.match(asked, in: apps)?.name }

    func testSpacesHyphensAndCaseDoNotMatter() throws {
        for asked in ["text edit", "Text Edit", "text-edit", "TEXTEDIT", "TextEdit"] {
            XCTAssertEqual(try match(asked), "TextEdit", asked)
        }
        XCTAssertEqual(try match("face time"), "FaceTime")
        XCTAssertEqual(try match("quick time player"), "QuickTime Player")
        XCTAssertEqual(try match("visual-studio code"), "Visual Studio Code")
        XCTAssertEqual(try match("i term"), "iTerm")
    }

    func testANearMissIsNoMatch() throws {
        for asked in ["text edits", "text", "edit", "text edit app", "tex edit", "note", "vs code", "face.time", "", " - "] {
            XCTAssertNil(try match(asked), asked)
        }
    }

    func testTwoAppsWithTheSameKeyAreRefused() {
        let two = apps + [NamedApp(name: "Text-Edit", path: "/Applications/Text-Edit.app")]
        XCTAssertThrowsError(try AppNames.match("text edit", in: two)) { error in
            XCTAssertTrue("\(error)".contains("TextEdit") && "\(error)".contains("Text-Edit"), "\(error)")
        }
    }

    // FindMy.app shows as "Find My", and an app may be installed twice: still one app.
    func testOneAppUnderTwoNamesOrInTwoFoldersIsOne() throws {
        let findMy = [NamedApp(name: "FindMy", path: "/a/FindMy.app"), NamedApp(name: "Find My", path: "/a/FindMy.app")]
        XCTAssertEqual(try AppNames.match("find my", in: findMy)?.path, "/a/FindMy.app")
        let copies = [NamedApp(name: "TextEdit", path: "/a/TextEdit.app"), NamedApp(name: "TextEdit", path: "/b/TextEdit.app")]
        XCTAssertEqual(try AppNames.match("text edit", in: copies, identity: { _ in "com.apple.TextEdit" })?.path,
                       "/a/TextEdit.app")
    }

    // The agent's blocklist is judged on the name it asks with, so only the app's own name may open for it.
    func testTheAgentMustStillUseTheRealName() throws {
        for (asked, real) in [("i term", "iTerm"), ("text edit", "TextEdit")] {
            XCTAssertEqual(try match(asked), real)
            XCTAssertTrue(aliasRefused(asked: asked, fileName: real, strict: true))
            XCTAssertFalse(aliasRefused(asked: asked, fileName: real, strict: false))
        }
    }
}
