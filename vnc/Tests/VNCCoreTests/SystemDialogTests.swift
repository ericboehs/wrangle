import CoreGraphics
import XCTest

@testable import VNCCore

final class SystemDialogTests: XCTestCase {
    private let browser = ScreenWindow(number: 1, pid: 10, owner: "Safari", bundle: "com.apple.Safari",
                                       bounds: CGRect(x: 0, y: 30, width: 1400, height: 900), system: true, regular: true)
    private func helper(_ owner: String = "storeuid", bundle: String = "com.apple.storeuid", number: Int = 2, layer: Int = 8,
                        x: Double = 500, width: Double = 420, height: Double = 200) -> ScreenWindow {
        ScreenWindow(number: number, pid: 20, owner: owner, bundle: bundle, layer: layer,
                     bounds: CGRect(x: x, y: 300, width: width, height: height), system: true)
    }
    private func other(layer: Int = 8, x: Double = 500) -> ScreenWindow {
        ScreenWindow(number: 3, pid: 30, owner: "Backup", bundle: "org.example.backup", layer: layer,
                     bounds: CGRect(x: x, y: 300, width: 420, height: 200), regular: true)
    }
    private let update = DialogFacts(subrole: "AXDialog", modal: true, buttons: ["Cancel", "Continue"], texts: [
        "Close This App to Update", "Click Continue to quit “Botsun” and complete the update."])
    private let owners = SystemDialog.Owners(blocked: ["app store", "terminal", "com.apple.appstore"],
                                             families: ["com.jetbrains."], hidden: ["1password"])

    private func found(_ windows: [ScreenWindow], front: pid_t = 10, _ facts: DialogFacts?) -> Int? {
        SystemDialog.find(windows, front: front) { _ in facts }?.number
    }

    func testFindsTheUpdateDialogOverTheBrowser() {
        XCTAssertEqual(found([helper(), browser], update), 2)
        // A window without a dialog's subrole still asks something when it is small and has a button.
        XCTAssertEqual(found([helper(), browser], DialogFacts(subrole: "AXStandardWindow", buttons: ["Continue"])), 2)
        XCTAssertNil(found([helper(), browser], DialogFacts(subrole: "AXStandardWindow", texts: ["Copying"])))
        XCTAssertNil(found([helper(), browser], nil))
    }

    func testLeavesOutWhatIsNoDialogOnTop() {
        // Under the app in front, even in part.
        XCTAssertNil(found([browser, helper(layer: 0)], update))
        // Notifications, the menu bar and its extras, menus, Wrangle's own windows, open and save panels.
        XCTAssertNil(found([helper("Notification Center", bundle: "com.apple.notificationcenterui"), browser], update))
        XCTAssertNil(found([helper("Control Center", bundle: "com.apple.controlcenter"), browser], update))
        XCTAssertNil(found([helper(layer: 25), browser], update))
        XCTAssertNil(found([helper(layer: 101), browser], update))
        XCTAssertNil(found([helper("Wrangle Voice", bundle: "com.ericboehs.wrangle.voice"), browser], update))
        XCTAssertNil(found([helper("Open and Save Panel Service", bundle: "com.apple.appkit.xpc.openAndSavePanelService"), browser], update))
        // Too small to be one.
        XCTAssertNil(found([helper(width: 80, height: 30), browser], update))
        // The app's own dialogs are its own, as before.
        XCTAssertNil(found([browser], update))
    }

    func testAnotherAppsWindowCountsOnlyWhenModalAndAboveTheFrontApp() {
        XCTAssertEqual(found([other(), browser], update), 3)
        XCTAssertNil(found([other(), browser], DialogFacts(subrole: "AXDialog", buttons: ["OK"])))
        XCTAssertNil(found([other(), browser], DialogFacts(subrole: "AXFloatingWindow", buttons: ["OK"])))
        XCTAssertNil(found([browser, other(layer: 0, x: 1500)], update))
    }

    func testAnOverlayAboveDoesNotHideItButAWindowDoes() {
        var overlay = other(layer: 1000)
        overlay.bounds = CGRect(x: 0, y: 0, width: 1500, height: 1000)
        let none = { (window: ScreenWindow) in window.number == 2 ? self.update : nil }
        XCTAssertEqual(SystemDialog.find([overlay, helper(), browser], front: 10, facts: none)?.number, 2)
        overlay.layer = 9
        XCTAssertNil(SystemDialog.find([overlay, helper(), browser], front: 10, facts: none))
    }

    /// The overlay with the pointer is over everything and never what asks something.
    func testThePointerOverlayIsNoDialog() {
        var overlay = helper("overlay-0123456789abcdef", bundle: "", number: 9, layer: 1000)
        XCTAssertNil(found([overlay, browser], update))
        XCTAssertEqual(found([overlay, helper(), browser], update), 2)
        overlay.owner = "overlay"
        XCTAssertEqual(found([overlay, browser], update), 9)
    }

    /// Known wherever they are: covered, or in front with no dialog that can be read.
    func testPromptsAreKnownByTheirProgram() {
        XCTAssertTrue(SystemDialog.asksPassword(helper("SecurityAgent", bundle: "com.apple.SecurityAgent", layer: 0)))
        XCTAssertFalse(SystemDialog.asksPassword(helper("SecurityAgent", bundle: "com.apple.SecurityAgent", width: 10, height: 10)))
        XCTAssertFalse(SystemDialog.asksPassword(helper()))
        XCTAssertTrue(SystemDialog.prompts(owner: "CoreServicesUIAgent", bundle: ""))
        XCTAssertTrue(SystemDialog.prompts(owner: "", bundle: "com.apple.UserNotificationCenter"))
        XCTAssertFalse(SystemDialog.prompts(owner: "Safari", bundle: "com.apple.Safari"))
    }

    /// A yes to a dialog's button is told from any other, so that it is good for nothing else.
    func testAQuestionAboutADialogIsKnownAgain() {
        guard case .ask(let reason) = answer(helper(), update, "Continue") else { return XCTFail("asks") }
        XCTAssertTrue(SystemDialog.isAsk(reason), reason)
        let place = ClickPlace(frame: nil, said: ["Continue"], row: [], lines: []).reason(at: .zero)
        XCTAssertFalse(SystemDialog.isAsk(place))
        XCTAssertFalse(SystemDialog.isAsk("the control there reads \"Delete\" (#1234)"))
    }

    /// A part of macOS that has come to the front itself is judged the same.
    func testASystemDialogInFrontIsOneToo() {
        XCTAssertEqual(found([helper("CoreServicesUIAgent", bundle: "com.apple.coreservices.uiagent"), browser], front: 20, nil), 2)
    }

    private func answer(_ window: ScreenWindow, _ facts: DialogFacts?, _ label: String, agent: Bool = false,
                        owners: SystemDialog.Owners? = nil) -> SystemDialog.Answer {
        SystemDialog.answer(window, facts, label: [label], agent: agent, owners: owners ?? (agent ? self.owners : nil))
    }
    private func asks(_ answer: SystemDialog.Answer) -> Bool { if case .ask = answer { true } else { false } }
    private func refuses(_ answer: SystemDialog.Answer) -> Bool { if case .refuse = answer { true } else { false } }

    func testApprovalsAskAndCancelDoesNot() {
        for label in ["Continue", "OK", "Allow", "Open", "Install", "Delete", "Restart", "Shut Down", "Quit", "Close", "", "Cancel Continue"] {
            XCTAssertTrue(asks(answer(helper(), update, label)), label)
            XCTAssertTrue(asks(answer(helper(), update, label, agent: true)), label)
        }
        for label in ["Cancel", "Not Now", "later", "Don’t Allow", "Remind Me Later…"] {
            XCTAssertEqual(answer(helper(), update, label), .press, label)
        }
        XCTAssertEqual(answer(helper(), update, "Cancel", agent: true), .press)
    }

    func testNobodyPressesAnythingInAPasswordPrompt() {
        let agentWindow = helper("SecurityAgent", bundle: "com.apple.SecurityAgent")
        XCTAssertEqual(found([agentWindow, browser], nil), 2)
        for agent in [true, false] {
            XCTAssertTrue(refuses(answer(agentWindow, nil, "Cancel", agent: agent)))
            XCTAssertTrue(refuses(answer(helper(), DialogFacts(texts: ["Sign in"], password: true), "OK", agent: agent)))
            XCTAssertTrue(refuses(answer(helper(), DialogFacts(texts: ["Use Touch ID to go on"]), "OK", agent: agent)))
        }
    }

    func testTheAgentNeverAnswersPermissionAndGatekeeperPrompts() {
        let prompt = DialogFacts(texts: ["“Zoom” would like to access the microphone."])
        let tcc = helper("UserNotificationCenter", bundle: "com.apple.UserNotificationCenter")
        let gatekeeper = helper("CoreServicesUIAgent", bundle: "com.apple.coreservices.uiagent")
        for window in [tcc, gatekeeper, helper()] {
            XCTAssertTrue(refuses(answer(window, prompt, "Allow", agent: true)))
            XCTAssertTrue(refuses(answer(window, prompt, "Cancel", agent: true)))
            XCTAssertTrue(asks(answer(window, prompt, "Allow")))
        }
    }

    func testTheAgentStaysOutOfBlockedAndUnreadableOnes() {
        XCTAssertTrue(refuses(answer(helper("App Store", bundle: "com.apple.AppStore"), update, "Cancel", agent: true)))
        XCTAssertTrue(refuses(answer(helper("x", bundle: "com.jetbrains.rider"), update, "OK", agent: true)))
        XCTAssertTrue(refuses(answer(helper(), nil, "OK", agent: true)))
        XCTAssertTrue(refuses(answer(helper(), DialogFacts(texts: ["Hi"], complete: false), "OK", agent: true)))
        XCTAssertTrue(refuses(SystemDialog.answer(helper(), update, label: ["OK"], agent: true, owners: nil)))
        XCTAssertTrue(owners.hides(helper("1Password", bundle: "")))
        XCTAssertFalse(owners.hides(helper("App Store")))
    }

    /// A yes holds for that button in that dialog; a countdown does not make it another.
    func testTheQuestionIsBoundToTheButtonAndTheDialog() {
        func after(_ seconds: Int) -> DialogFacts { DialogFacts(texts: ["Restarting in \(seconds) seconds"]) }
        XCTAssertEqual(answer(helper(), after(59), "Restart"), answer(helper(), after(8), "Restart"))
        XCTAssertNotEqual(answer(helper(), after(59), "Restart"), answer(helper(), update, "Restart"))
        XCTAssertNotEqual(answer(helper(), update, "Continue"), answer(helper(), update, "Quit"))
        XCTAssertNotEqual(answer(helper(), update, "Continue"), answer(helper(number: 9), update, "Continue"))
    }

    func testAButtonIsFoundByItsWholeName() {
        XCTAssertTrue(SystemDialog.hasButton("continue", update))
        XCTAssertFalse(SystemDialog.hasButton("update", update))
        XCTAssertFalse(SystemDialog.hasButton("continue", nil))
    }
}
