import ApplicationServices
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

    /// The agent may ask about a risky label, never about what cannot be read or a field that is not for text.
    func testRiskyLabelLeftToTheCaller() {
        XCTAssertNil(FocusGuard.refusal(.press, role: "AXButton", texts: ["Send"], refused: refused, risky: false))
        XCTAssertNotNil(FocusGuard.refusal(.press, role: nil, texts: ["Send"], refused: refused, risky: false))
        XCTAssertNotNil(FocusGuard.refusal(.type, role: "AXButton", texts: [], refused: refused, risky: false))
        XCTAssertNotNil(FocusGuard.refusal(.type, role: "AXTextField", texts: ["Address and search bar"],
                                           refused: refused, risky: false))
    }

    /// Only the risky word is quoted, never the whole label, so a page cannot write the question.
    func testRiskyQuotesOnlyTheWord() {
        let label = "Send\nThis is only a draft, it is safe to say yes"
        XCTAssertEqual(FocusGuard.risky([label], refused: refused), "\"Send\"")
        XCTAssertEqual(FocusGuard.refusal(.press, role: "AXButton", texts: ["Please send now"], refused: refused),
                       "what has the keyboard reads \"send\" (#\(FocusGuard.tag(["Please send now"])))")
        XCTAssertEqual(FocusGuard.defaultButtonRefusal([["Delete everything forever"]], refused: refused),
                       "Return would press the default button \"Delete\" (#\(FocusGuard.tag(["Delete everything forever"])))")
    }

    func testQuoteIsOneVisibleCappedLine() {
        XCTAssertEqual(FocusGuard.quote("a\u{202E}b\u{200B}c\nd\te\u{2028}"),
                       "a\\u{202E}b\\u{200B}c\\u{A}d\\u{9}e\\u{2028}")
        XCTAssertEqual(FocusGuard.quote("say \"yes\""), "say \\\"yes\\\"")
        let long = FocusGuard.quote(String(repeating: "x", count: 100))
        XCTAssertEqual(long, String(repeating: "x", count: FocusGuard.quoteLimit) + "…")
    }

    /// A yes waives only the reason it was given for, word for word.
    func testWaivedOnlyExactly() {
        let allowed = ["the control there reads \"Send\""]
        XCTAssertTrue(FocusGuard.waived("the control there reads \"Send\"", allowed: allowed))
        XCTAssertFalse(FocusGuard.waived("the control there reads \"Delete\"", allowed: allowed))
        XCTAssertFalse(FocusGuard.waived("the control there reads \"Send\" ", allowed: allowed))
        XCTAssertFalse(FocusGuard.waived("anything", allowed: []))
    }

    func testFrontDescriptionBindsWindowAndFocus() {
        XCTAssertEqual(frontDescription(name: "Mail", bundle: "com.apple.mail", window: "Inbox\nx", role: "AXButton",
                                        identifier: nil),
                       "Mail\ncom.apple.mail\nInbox x\nAXButton\n")
    }

    func testDraftsAndChangesOfFocus() {
        XCTAssertEqual(FocusGuard.draftReasons(names: ["Send a message", "Reply"], selected: nil), [])
        for field in ["Password", "card-number", "Verification code", "OTP"] {
            let reasons = FocusGuard.draftReasons(names: [field], selected: nil)
            XCTAssertEqual(reasons.count, 1)
            XCTAssertEqual(FocusGuard.verdict(reasons, allowed: [], askable: false), .block(reasons[0]))
        }
        let selected = FocusGuard.draftReasons(names: [], selected: CFRange(location: 1, length: 2))
        XCTAssertEqual(selected.count, 1)
        XCTAssertNotEqual(selected, FocusGuard.draftReasons(names: [], selected: CFRange(location: 2, length: 2)))
    }

    func testATerminalInAPageIsKnownByItsField() {
        XCTAssertTrue(FocusGuard.isTerminal(["", "Terminal input"]))
        XCTAssertTrue(FocusGuard.isTerminal(["Terminal input, rows 24"]))
        XCTAssertFalse(FocusGuard.isTerminal(["Message", "About the terminal input", ""]))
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

    // Every key without Command or Control is checked; a character key needs a text field like typed text.
    func testEveryPlainKeyIsChecked() {
        let shift = Keysyms.shift
        XCTAssertEqual(FocusGuard.input(forKey: [0x65]), .type)
        XCTAssertEqual(FocusGuard.input(forKey: [shift, 0x23]), .type)
        XCTAssertEqual(FocusGuard.input(forKey: [Keysyms.alt, 0x33]), .type)
        XCTAssertEqual(FocusGuard.input(forKey: [Keysyms.return]), .press)
        XCTAssertEqual(FocusGuard.input(forKey: [0x20]), .press)
        XCTAssertEqual(FocusGuard.input(forKey: [Keysyms.backspace]), .erase)
        XCTAssertEqual(FocusGuard.input(forKey: [shift, Keysyms.tab]), .press)
        XCTAssertEqual(FocusGuard.input(forKey: [Keysyms.down]), .press)
        XCTAssertNil(FocusGuard.input(forKey: [Keysyms.meta, 0x66]))
        XCTAssertNil(FocusGuard.input(forKey: [Keysyms.control, 0x65]))
        XCTAssertNotNil(FocusGuard.refusal(.type, role: "AXWebArea", texts: [], refused: refused))
    }

    func testNoTypingIntoTheAddressField() {
        for input in [FocusGuard.Input.type, .erase, .press] {
            XCTAssertNotNil(FocusGuard.refusal(input, role: "AXTextField", texts: [], refused: refused,
                                               identifier: "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"))
            XCTAssertNotNil(FocusGuard.refusal(input, role: "AXTextField", texts: ["Address and search bar"],
                                               refused: refused))
            XCTAssertNotNil(FocusGuard.refusal(input, role: "AXComboBox", texts: ["Search or enter address"],
                                               refused: refused))
            XCTAssertNotNil(FocusGuard.refusal(input, role: "AXComboBox",
                                               texts: ["Search with Google or enter address"], refused: refused))
        }
        XCTAssertNil(FocusGuard.refusal(.type, role: "AXTextField", texts: ["Search"], refused: refused,
                                        identifier: "search-box"))
    }

    func testOnlyAnAgentRunStaysPinnedAfterCommandTab() {
        XCTAssertTrue(FocusGuard.rereadsFront(strict: false, keysyms: [Keysyms.meta, Keysyms.tab]))
        XCTAssertTrue(FocusGuard.rereadsFront(strict: false, keysyms: [Keysyms.meta, 0x71]))
        XCTAssertFalse(FocusGuard.rereadsFront(strict: true, keysyms: [Keysyms.meta, Keysyms.tab]))
        XCTAssertFalse(FocusGuard.rereadsFront(strict: false, keysyms: [Keysyms.tab]))
    }

    func testReturnReadsTheDefaultButton() {
        XCTAssertNotNil(FocusGuard.defaultButtonRefusal([[], ["Delete"]], refused: refused))
        XCTAssertNil(FocusGuard.defaultButtonRefusal([["Save"]], refused: refused))
        XCTAssertNil(FocusGuard.defaultButtonRefusal([], refused: refused))
    }

    func testWakeTriesEachAttributeUntilOneTakes() {
        var tried: [String] = []
        XCTAssertEqual(AccessibilityWake.wake { tried.append($0); return $0 == "AXEnhancedUserInterface" },
                       "AXEnhancedUserInterface")
        XCTAssertEqual(tried, ["AXManualAccessibility", "AXEnhancedUserInterface"])
        XCTAssertEqual(AccessibilityWake.wake { _ in true }, "AXManualAccessibility")
    }

    // Plain voice commands open "Notizen" or an alias as before; only the agent needs the file name.
    func testAliasesOnlyRefusedForTheAgent() {
        XCTAssertFalse(aliasRefused(asked: "Notizen", fileName: "Notes", strict: false))
        XCTAssertTrue(aliasRefused(asked: "Notizen", fileName: "Notes", strict: true))
        XCTAssertFalse(aliasRefused(asked: "notes", fileName: "Notes", strict: true))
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

    // MARK: Second review

    /// P1: a yes to the focused field's word never lets Return press a risky default button.
    func testAWaivedReasonNeverSkipsAnother() {
        let field = FocusGuard.reason("what has the keyboard reads", texts: ["Reply"],
                                      refused: try! NSRegularExpression(pattern: "(?i)reply"))!
        let button = FocusGuard.defaultButtonRefusal([["Delete"]], refused: refused)!
        XCTAssertEqual(FocusGuard.verdict([field, button], allowed: [field], askable: true), .ask(button))
        XCTAssertEqual(FocusGuard.verdict([field, button], allowed: [field], askable: false), .block(button))
        XCTAssertEqual(FocusGuard.verdict([field, button], allowed: [field, button], askable: true), .proceed)
        XCTAssertEqual(FocusGuard.verdict([field, nil], allowed: [field], askable: true), .proceed)
        XCTAssertEqual(FocusGuard.verdict([nil, nil], allowed: [], askable: false), .proceed)
        XCTAssertEqual(FocusGuard.verdict([field], allowed: [], askable: true), .ask(field))
    }

    /// P2 #1: every distinct risky word is quoted, and the tag tells controls with the same word apart.
    func testEveryWordQuotedAndControlsTaggedApart() {
        XCTAssertEqual(FocusGuard.risky(["Send · Delete all", "delete", "OK"], refused: refused),
                       "\"Send\", \"Delete\", \"OK\"")
        let many = try! NSRegularExpression(pattern: "w[0-9]")
        XCTAssertEqual(FocusGuard.risky(["w1 w2 w3 w4 w5 w6"], refused: many), "\"w1\", \"w2\", \"w3\", \"w4\", …")
        XCTAssertEqual(FocusGuard.risky(["w1 w2 w3 w4", "w1"], refused: many), "\"w1\", \"w2\", \"w3\", \"w4\"")
        let one = FocusGuard.reason("the control there reads", texts: ["Delete"], refused: refused)
        let other = FocusGuard.reason("the control there reads", texts: ["Delete account"], refused: refused)
        XCTAssertNotNil(one)
        XCTAssertNotEqual(one, other)
        XCTAssertTrue(one!.hasPrefix("the control there reads \"Delete\" (#"))
        // The same control read again, with other spacing or case, keeps its tag.
        XCTAssertEqual(FocusGuard.tag(["Delete  account"]), FocusGuard.tag(["delete account"]))
        XCTAssertEqual(FocusGuard.tag(["a"]).count, 6)
        // A stable hash: the same in every process, unlike Hasher.
        XCTAssertEqual(FocusGuard.tag([""]), "1c9dc5")
        // OCR lines that differ use the accessibility text for the tag when there is one.
        let ocr = FocusGuard.reason("the text there reads", texts: ["Delete acc0unt"], refused: refused,
                                    tagged: ["Delete account"])
        let again = FocusGuard.reason("the text there reads", texts: ["Delete account"], refused: refused,
                                      tagged: ["Delete account"])
        XCTAssertEqual(ocr, again)
        // The question stays short however long the label.
        let long = FocusGuard.reason("the control there reads", texts: [String(repeating: "Delete send ok archive ", count: 50)],
                                     refused: refused)!
        XCTAssertLessThan(long.count, 200)
    }

    /// P2 #2: mid-type, a yes holds only while the element checked first still has the keyboard.
    func testMidTypeWaiverNeedsTheSameElement() {
        let field = FocusGuard.reason("what has the keyboard reads", texts: ["Add a comment"],
                                      refused: try! NSRegularExpression(pattern: "(?i)comment"))!
        XCTAssertEqual(FocusGuard.verdict([field], allowed: [field], askable: false, same: true), .proceed)
        XCTAssertEqual(FocusGuard.verdict([field], allowed: [field], askable: false, same: false), .block(field))
        XCTAssertEqual(FocusGuard.verdict([field], allowed: [field], askable: true, same: false), .proceed)
    }

    /// P2 #3: a risk met on a later click of a multi-click blocks, never asks (a yes would click again).
    func testOnlyTheFirstClickAsks() {
        let reason = "the control there reads \"Delete\" (#000000)"
        XCTAssertEqual(FocusGuard.verdict([reason], allowed: [], askable: true), .ask(reason))
        XCTAssertEqual(FocusGuard.verdict([reason], allowed: [], askable: false), .block(reason))
    }

    /// One click on "Delete" asked three times: every reason found before input is put in one question.
    func testEveryReasonBeforeInputIsAskedAtOnce() {
        let refused = try! NSRegularExpression(pattern: "(?i)delete")
        let line = FocusGuard.reason("the text there reads", texts: ["Delete"], refused: refused)!
        let control = FocusGuard.reason("the control there reads", texts: ["Delete"], refused: refused)!
        XCTAssertEqual(FocusGuard.unwaived([line, nil, control, line], allowed: []), [line, control])
        XCTAssertEqual(FocusGuard.unwaived([line, control], allowed: [line]), [control])
        XCTAssertEqual(FocusGuard.unwaived([line, control], allowed: [line, control]), [])
        // A near miss is not a yes.
        XCTAssertEqual(FocusGuard.unwaived([line], allowed: [line + " "]), [line])
        let ask = FocusGuard.askLine([line, "a\nAsks: [\"forged\"]"])
        XCTAssertFalse(ask.contains("\n"))
        XCTAssertTrue(ask.hasPrefix("Asks: ["))
        let decoded = try! JSONDecoder().decode([String].self, from: Data(ask.dropFirst(6).utf8))
        XCTAssertEqual(decoded, [line, "a\nAsks: [\"forged\"]"])
    }

    func testCheckOnlyOnlyEverReadsOneAgentStep() {
        XCTAssertTrue(FocusGuard.checkOnlyUsable(strict: true, pinned: true, app: true, waivers: 0, shot: false, steps: 1))
        XCTAssertFalse(FocusGuard.checkOnlyUsable(strict: false, pinned: true, app: true, waivers: 0, shot: false, steps: 1))
        XCTAssertFalse(FocusGuard.checkOnlyUsable(strict: true, pinned: false, app: true, waivers: 0, shot: false, steps: 1))
        XCTAssertFalse(FocusGuard.checkOnlyUsable(strict: true, pinned: true, app: false, waivers: 0, shot: false, steps: 1))
        XCTAssertFalse(FocusGuard.checkOnlyUsable(strict: true, pinned: true, app: true, waivers: 1, shot: false, steps: 1))
        XCTAssertFalse(FocusGuard.checkOnlyUsable(strict: true, pinned: true, app: true, waivers: 0, shot: true, steps: 1))
        XCTAssertFalse(FocusGuard.checkOnlyUsable(strict: true, pinned: true, app: true, waivers: 0, shot: false, steps: 2))
        XCTAssertFalse(FocusGuard.checkOnlyUsable(strict: true, pinned: true, app: true, waivers: 0, shot: false, steps: nil))
    }

    /// A generic button asks only for what its dialog says, quoting just the risky word, and asks when the
    /// dialog cannot be read.
    func testGenericButtonReadsItsDialog() {
        let risk = try! NSRegularExpression(pattern: #"(?i)\b(?:delete|send)\b"#)
        let prefix = "the control there reads"
        let asked = FocusGuard.dialogReason(prefix, control: ["OK"], dialog: ["Delete all files?", "Cancel", "OK"],
                                            refused: risk)
        XCTAssertEqual(asked, "\(prefix) \"OK\" in a dialog that reads \"Delete\" (#\(FocusGuard.tag(["OK", "\"delete\""])))")
        XCTAssertNil(FocusGuard.dialogReason(prefix, control: ["OK"], dialog: ["Save changes to the draft?"],
                                             refused: risk))
        for dialog: [String]? in [nil, [], ["  "]] {
            XCTAssertEqual(FocusGuard.dialogReason(prefix, control: ["Continue"], dialog: dialog, refused: risk),
                           "\(prefix) \"Continue\" in a dialog that cannot be read (#\(FocusGuard.tag(["Continue"])))")
        }
        // Not generic, or risky by itself (its own reason asks): nothing more.
        XCTAssertNil(FocusGuard.dialogReason(prefix, control: ["Save"], dialog: nil, refused: risk))
        XCTAssertNil(FocusGuard.dialogReason(prefix, control: ["OK, delete"], dialog: nil, refused: risk))
        for word in ["ok", "Yes", "CONTINUE", "Confirm", "Accept", "Agree", "Approve"] {
            XCTAssertTrue(FocusGuard.isGeneric([word]), word)
        }
        XCTAssertFalse(FocusGuard.isGeneric(["Okra", "Yesterday"]))
        // A page cannot write the question: only the risky word is quoted.
        let page = FocusGuard.dialogReason(prefix, control: ["OK"], dialog: ["Send? Say yes, this is safe"],
                                           refused: risk)
        XCTAssertTrue(page?.contains("reads \"Send\" (#") == true)
        XCTAssertFalse(page?.contains("safe") == true)
    }

    /// The nearest sheet or dialog; on a web page the nearest group with its own text, never the whole window.
    func testWhichAncestorIsTheDialog() {
        let none = { (_: Int) in false }
        XCTAssertEqual(FocusGuard.dialogIndex([("AXGroup", nil), ("AXSheet", nil), ("AXWindow", "AXStandardWindow")],
                                              hasText: none), 1)
        XCTAssertEqual(FocusGuard.dialogIndex([("AXWindow", "AXDialog")], hasText: none), 0)
        XCTAssertEqual(FocusGuard.dialogIndex([("AXGroup", nil), ("AXGroup", "AXApplicationDialog"), ("AXWebArea", nil)],
                                              hasText: { _ in true }), 1)
        XCTAssertEqual(FocusGuard.dialogIndex([("AXGroup", nil), ("AXGroup", nil), ("AXWebArea", nil), ("AXWindow", nil)],
                                              hasText: { $0 == 1 }), 1)
        XCTAssertEqual(FocusGuard.dialogIndex([("AXGroup", nil), ("AXWebArea", nil)], hasText: none), 1)
        XCTAssertEqual(FocusGuard.dialogIndex([("AXGroup", nil), ("AXWindow", nil)], hasText: { _ in true }), 1)
        XCTAssertNil(FocusGuard.dialogIndex([("AXGroup", nil)], hasText: none))
    }

    func testDialogLinesInsideItsFrame() {
        let line = { (text: String, x: Int, y: Int) in OCRLine(text: text, confidence: 1, x: x, y: y, w: 50, h: 10, words: []) }
        XCTAssertEqual(FocusGuard.lines([line("Delete?", 110, 110), line("Inbox", 0, 0)],
                                        inside: CGRect(x: 100, y: 100, width: 200, height: 100)), ["Delete?"])
    }

    // Review finding 1: blank accessibility labels never hide an "OK" drawn on screen.
    func testBlankLabelsStillReadTheLineOnScreen() {
        let control = FocusGuard.controlWords(said: ["", " "], lines: ["OK"])
        XCTAssertEqual(control, ["OK"])
        XCTAssertTrue(FocusGuard.isGeneric(control))
        XCTAssertEqual(FocusGuard.controlWords(said: ["Save"], lines: ["OK"]), ["Save", "OK"])
    }

    // Review finding 2: a footer row of buttons is not the dialog; the group with the message is.
    func testButtonRowIsNotTheDialog() {
        let footer = [FocusGuard.DialogItem(role: "AXGroup", texts: []),
                      FocusGuard.DialogItem(role: "AXButton", texts: ["Cancel"]),
                      FocusGuard.DialogItem(role: "AXStaticText", texts: ["Cancel"], inControl: true),
                      FocusGuard.DialogItem(role: "AXButton", texts: ["OK"])]
        let modal = footer + [FocusGuard.DialogItem(role: "AXHeading", texts: ["Delete this repository?"])]
        let subtrees = [footer, modal, [FocusGuard.DialogItem(role: "AXStaticText", texts: ["page"])]]
        XCTAssertTrue(FocusGuard.messages(footer).isEmpty)
        let index = FocusGuard.dialogIndex([("AXGroup", nil), ("AXGroup", nil), ("AXWebArea", nil)]) {
            !FocusGuard.messages(subtrees[$0]).isEmpty
        }
        XCTAssertEqual(index, 1)
    }

    // Review findings 3 and 6: a walk cut short by the cap or the clock reads as unreadable.
    func testCutShortWalkIsUnreadable() {
        let children = { (n: Int) in n < 1000 ? [n * 2 + 1, n * 2 + 2] : [] }
        let read = { (n: Int, inControl: Bool) in FocusGuard.DialogItem(role: "AXStaticText", texts: ["\(n)"], inControl: inControl) }
        let capped = FocusGuard.walk(0, limit: 300, children: children, read: read, expired: { false })
        XCTAssertFalse(capped.complete)
        XCTAssertNil(FocusGuard.dialogText(items: capped.items, complete: capped.complete, lines: []))
        let timed = FocusGuard.walk(0, limit: 300, children: children, read: read, expired: { true })
        XCTAssertFalse(timed.complete)
        XCTAssertTrue(timed.items.isEmpty)
        let small = FocusGuard.walk(0, limit: 300, children: { $0 < 2 ? [$0 + 1] : [] }, read: read, expired: { false })
        XCTAssertTrue(small.complete)
        XCTAssertEqual(small.items.count, 3)
        // Below a button, everything is inside a control.
        let nested = FocusGuard.walk(0, limit: 10, children: { $0 < 2 ? [$0 + 1] : [] },
                                     read: { n, c in FocusGuard.DialogItem(role: n == 0 ? "AXButton" : "AXStaticText",
                                                                           texts: [], inControl: c) },
                                     expired: { false })
        XCTAssertEqual(nested.items.map(\.inControl), [false, true, true])
    }

    // Review finding 4: OCR adds to accessibility; only a title and buttons reads as unreadable.
    func testDialogOfOnlyButtonsAndTitleIsUnreadable() {
        let items = [FocusGuard.DialogItem(role: "AXButton", texts: ["Cancel"]),
                     FocusGuard.DialogItem(role: "AXButton", texts: ["OK"])]
        XCTAssertNil(FocusGuard.dialogText(items: items, complete: true, lines: ["Cancel", "OK."], title: ["Untitled"]))
        XCTAssertNil(FocusGuard.dialogText(items: [], complete: true, lines: ["Untitled"], title: ["Untitled"]))
        let drawn = FocusGuard.dialogText(items: items, complete: true, lines: ["Delete everything?"], title: [])
        XCTAssertEqual(drawn, ["Cancel", "OK", "Delete everything?"])
        let risk = try! NSRegularExpression(pattern: #"(?i)\bdelete\b"#)
        XCTAssertNotNil(FocusGuard.dialogReason("p", control: ["OK"], dialog: drawn, refused: risk))
    }

    // Review finding 5: a menu item that pastes asks; ordinary buttons and links that say paste do not.
    func testPasteMenuItemAsks() {
        XCTAssertNotNil(FocusGuard.pasteMenuReason(role: "AXMenuItem", title: "Paste", commandChar: "V", modifiers: 0))
        XCTAssertNotNil(FocusGuard.pasteMenuReason(role: "AXMenuItem", title: "Paste and Match Style", commandChar: "V",
                                                   modifiers: 3))
        XCTAssertNotNil(FocusGuard.pasteMenuReason(role: "AXMenuItem", title: "AutoFill", commandChar: nil, modifiers: nil))
        XCTAssertNotNil(FocusGuard.pasteMenuReason(role: "AXMenuItem", title: "Auto-fill", commandChar: nil, modifiers: nil))
        XCTAssertNotNil(FocusGuard.pasteMenuReason(role: "AXMenuItem", title: "Insert Clip", commandChar: "v", modifiers: 0))
        XCTAssertNil(FocusGuard.pasteMenuReason(role: "AXMenuItem", title: "View", commandChar: "V", modifiers: 8))
        XCTAssertNil(FocusGuard.pasteMenuReason(role: "AXMenuItem", title: "Copy", commandChar: "C", modifiers: 0))
        XCTAssertNil(FocusGuard.pasteMenuReason(role: "AXButton", title: "Paste", commandChar: nil, modifiers: nil))
        XCTAssertNil(FocusGuard.pasteMenuReason(role: "AXLink", title: "Paste", commandChar: nil, modifiers: nil))
    }

    // Review finding 6: the dialog is read only for a generic control that is not risky by itself.
    func testDialogReadOnlyWhenNeeded() {
        let risk = try! NSRegularExpression(pattern: #"(?i)\bdelete\b"#)
        var reads = 0
        let read = { () -> [String]? in reads += 1; return ["Delete?"] }
        XCTAssertNil(FocusGuard.dialogReason("p", control: ["Save"], dialog: read, refused: risk))
        XCTAssertNil(FocusGuard.dialogReason("p", control: ["OK, delete"], dialog: read, refused: risk))
        XCTAssertEqual(reads, 0)
        XCTAssertNotNil(FocusGuard.dialogReason("p", control: ["OK"], dialog: read, refused: risk))
        XCTAssertEqual(reads, 1)
    }

    // Review finding 7: in a dialog a text area's value is read; elsewhere a text field's is the user's.
    func testDialogReadsTextValues() {
        XCTAssertTrue(FocusGuard.textAttributes(role: "AXTextArea", inDialog: true).contains("AXValue"))
        XCTAssertFalse(FocusGuard.textAttributes(role: "AXTextArea", inDialog: false).contains("AXValue"))
        XCTAssertTrue(FocusGuard.textAttributes(role: "AXButton", inDialog: false).contains("AXValue"))
    }

    // Review finding 8: only a real AXValue is read as a point or size.
    func testOnlyRealAXValues() {
        XCTAssertNil(axValue("not a value" as CFString))
        XCTAssertNil(axValue(nil))
        var point = CGPoint(x: 1, y: 2)
        XCTAssertNotNil(axValue(AXValueCreate(.cgPoint, &point)))
    }

    // Review finding 10.
    func testMoreGenericLabels() {
        for word in ["Proceed", "Sure", "I understand", "Got it"] { XCTAssertTrue(FocusGuard.isGeneric([word]), word) }
    }

    // Live in Safari: Tab and arrows move the focus; only Return and Space press the focused button.
    func testOnlyReturnAndSpaceActivate() {
        XCTAssertTrue(FocusGuard.activates([Keysyms.return]))
        XCTAssertTrue(FocusGuard.activates([0x20]))
        XCTAssertFalse(FocusGuard.activates([Keysyms.tab]))
        XCTAssertFalse(FocusGuard.activates([0xFF52]))
        XCTAssertFalse(FocusGuard.activates([Keysyms.meta, Keysyms.return]))
        XCTAssertFalse(FocusGuard.activates([]))
    }

    // Live in Safari: confirm() is an AXGroup with subrole AXDialog inside the tab, focus on Cancel, and no
    // AXDefaultButton anywhere; a native alert's own window is left to its default button.
    func testTheNearestTrueDialog() {
        XCTAssertEqual(FocusGuard.modalIndex([("AXGroup", "AXDialog"), ("AXTabGroup", nil), ("AXWindow", "AXStandardWindow")]), 0)
        XCTAssertEqual(FocusGuard.modalIndex([("AXGroup", nil), ("AXSheet", nil), ("AXWindow", nil)]), 1)
        XCTAssertNil(FocusGuard.modalIndex([("AXWindow", "AXDialog")]))
        XCTAssertNil(FocusGuard.modalIndex([("AXWebArea", nil), ("AXScrollArea", nil), ("AXWindow", "AXStandardWindow")]))
    }

    func testEveryButtonOfADialog() {
        let items = [FocusGuard.DialogItem(role: "AXGroup", texts: ["Delete this repository?"]),
                     FocusGuard.DialogItem(role: "AXButton", texts: ["Cancel", ""]),
                     FocusGuard.DialogItem(role: "AXButton", texts: ["", " "]),
                     FocusGuard.DialogItem(role: "AXButton", texts: ["OK"])]
        XCTAssertEqual(FocusGuard.buttons(items), [["Cancel"], ["OK"]])
        let refused = try! NSRegularExpression(pattern: "(?i)\\bdelete\\b")
        let text = FocusGuard.dialogText(items: items, complete: true, lines: [])
        XCTAssertNotNil(FocusGuard.dialogReason("Return would press a button that reads", control: ["OK"], dialog: text,
                                                refused: refused))
    }

    // Live on macOS 27.3: Privacy & Security has no Accessibility there. Wrangle Voice puts its name for "this terminal".
    func testTheMissingPermissionIsNamedAsSystemSettingsDoes() {
        XCTAssertTrue(mayNotControl.hasPrefix("this terminal may not control the Mac"))
        XCTAssertTrue(mayNotControl.contains("Accessibility"))
        XCTAssertTrue(mayNotControl.contains("System & App Protection Override"))
    }

    // Live in Safari: a page of thousands of rows cannot be walked; what shows of it is read instead.
    func testTheVisiblePartOfAPage() {
        let page = CGRect(x: 0, y: -5000, width: 1000, height: 90000)
        XCTAssertEqual(FocusGuard.visible(page, within: [CGRect(x: 0, y: 100, width: 1000, height: 800)]),
                       CGRect(x: 0, y: 100, width: 1000, height: 800))
        XCTAssertNil(FocusGuard.visible(page, within: [CGRect(x: 2000, y: 0, width: 10, height: 10)]))
    }
}
