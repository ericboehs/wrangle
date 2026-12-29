import CoreGraphics
import XCTest

@testable import VNCCore

final class NamesFirstTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1000, height: 800)

    private final class Item {
        var node: NamedNode
        let children: [Item]
        init(_ role: String, _ names: [String] = [], help: String = "", subrole: String = "",
             in frame: CGRect = CGRect(x: 100, y: 100, width: 160, height: 30), enabled: Bool = true, holds children: [Item] = []) {
            node = NamedNode(role: role, subrole: subrole, names: names, help: help, frame: frame, enabled: enabled)
            self.children = children
        }
    }

    private func at(_ x: Double, _ y: Double, _ w: Double = 160, _ h: Double = 30) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

    private func walk(_ roots: [Item], limit: Int = 1000) -> NamedTree {
        NamedTree.walk(roots, display: display, limit: limit, expired: { false }, read: { ($0.node, $0.children) }).tree
    }

    private func page(_ items: [Item], beside: [Item] = [], title: String = "GitHub") -> [Item] {
        [Item("AXWindow", [title], in: at(0, 0, 900, 700), holds: beside + [Item("AXWebArea", in: at(0, 60, 900, 640), holds: items)])]
    }

    private func link(_ name: String, shows: String? = nil, in frame: CGRect = CGRect(x: 100, y: 100, width: 160, height: 30),
                      enabled: Bool = true, help: String = "") -> Item {
        let inside = shows.map { [Item("AXStaticText", [$0], in: frame.insetBy(dx: 10, dy: 5))] } ?? []
        return Item("AXLink", [name], help: help, in: frame, enabled: enabled, holds: inside)
    }

    private func why(_ query: String, _ tree: NamedTree, loaded: Bool = true) -> NamesDecline? {
        guard case .failure(let reason) = tree.certain(query, loaded: { _ in loaded }) else { return nil }
        return reason
    }

    private func target(_ query: String, _ tree: NamedTree) throws -> NamedTarget {
        try tree.certain(query, loaded: { _ in true }).get()
    }

    func testVisibleWalkDoesNotClaimWholeDocument() throws {
        let far = at(100, 1000)
        let outside = Item("AXGroup", in: far, holds: [link("Garden", in: far), link("Forest", in: far)])
        let row = Item("AXRow", in: .zero, holds: [link("Garden")])
        let roots = page([outside, row, link("Garden", in: at(100, 20))])
        func visible(_ items: [Item], limit: Int) -> NamedTree {
            NamedTree.walk(items, display: display, limit: limit, visibleFirst: true,
                           expired: { false }, read: { ($0.node, $0.children) }).tree
        }
        let tree = visible(roots, limit: 6)
        XCTAssertNoThrow(try target("Garden", tree))
        XCTAssertTrue(tree.ordinary(at: CGPoint(x: 110, y: 110), refused: nil, address: url))
        XCTAssertFalse(tree.readEntireDocument)
        XCTAssertEqual(tree.remainingSearchBudget(1.5, spent: 0.25), 2.75)
        XCTAssertEqual(tree.remainingSearchBudget(1.5, spent: 1.5), 1.5)
        XCTAssertNil(tree.beyond("Forest", loaded: { _ in true }, collapsed: { _ in false }))
        XCTAssertEqual(why("Garden", visible(roots, limit: 5)), .cutShort)
        let full = walk([Item("AXScrollArea", in: display, holds: page([outside, link("Garden")]))])
        XCTAssertEqual(full.remainingSearchBudget(1.5, spent: 0.25), 1.5)
        XCTAssertNotNil(full.beyond("Forest", loaded: { _ in true }, collapsed: { _ in false }))
        XCTAssertNil(full.beyond("Garden", loaded: { _ in true }, collapsed: { _ in false }))
        let scroll = Item("AXScrollArea", in: at(90, 90, 300, 200), holds: [link("Garden", in: at(100, 400))])
        XCTAssertNoThrow(try target("Garden", visible(page([link("Garden"), scroll]), limit: 10)))
        XCTAssertEqual(why("Garden", visible(page([link("Garden"), link("Garden", in: at(100, 220))]), limit: 10)), .several)
    }

    func testPageDialogExcludesEvenBackgroundWordsMissingFromAccessibility() throws {
        for role in ["AXApplicationDialog", "AXApplicationAlertDialog"] {
            let dialog = Item("AXGroup", subrole: role, holds: [link("Details")])
            dialog.node.modal = true
            let tree = walk(page([link("News"), dialog]))
            XCTAssertEqual(why("News", tree), .pageDialog)
            XCTAssertEqual(why("Invisible", tree), .pageDialog)
            XCTAssertNoThrow(try target("Details", tree))
        }
    }

    func testNonmodalPageDialogsDoNotOwnThePage() throws {
        let cookie = Item("AXGroup", subrole: "AXApplicationDialog", in: at(100, 400), holds: [link("Cookies", in: at(100, 400))])
        let chat = Item("AXGroup", subrole: "AXApplicationDialog", holds: [link("Chat")])
        let tree = walk(page([cookie, chat, link("News", in: at(100, 200))]))
        for name in ["News", "Cookies", "Chat"] { XCTAssertNoThrow(try target(name, tree)) }
        XCTAssertNoThrow(try target("Chat", walk(page([chat]))))
        // Safari may omit AXModal and prune the background. No dialog
        // owns a working link, but the backdrop cannot speak for missing text.
        XCTAssertTrue(tree.dialogAllows(hitInside: false, reachesWords: true))
        XCTAssertFalse(tree.dialogAllows(hitInside: false, reachesWords: false))
        chat.node.modal = true
        XCTAssertNoThrow(try target("Cookies", walk(page([cookie, chat]))))
    }

    func testUnnamedControlsButNotBackdropsCanAnswerForDialogWords() {
        let tree = walk(page([]))
        XCTAssertTrue(tree.realPageHit(role: "AXTextField", subrole: nil))
        XCTAssertTrue(tree.realPageHit(role: "AXImage", subrole: nil))
        XCTAssertFalse(tree.realPageHit(role: "AXGroup", subrole: "AXApplicationDialog"))
        XCTAssertFalse(tree.realPageHit(role: "AXGroup", subrole: nil))
        XCTAssertTrue(tree.realPageHit(role: "AXGroup", subrole: nil, named: true))
        XCTAssertFalse(tree.realPageHit(role: "AXWebArea", subrole: nil))
        XCTAssertFalse(tree.realPageHit(role: nil, subrole: nil))
    }

    func testQuickClickProofRequiresExactNewLinkNotButtonOrFilm() {
        let destination = url(2)?.absoluteString
        XCTAssertTrue(LookOnce.reached(url(2), before: url(1), after: destination))
        XCTAssertFalse(LookOnce.reached(nil, before: url(1), after: destination))
        XCTAssertFalse(LookOnce.reached(url(2), before: url(2), after: destination))
        XCTAssertFalse(LookOnce.reached(url(2), before: nil, after: destination))
        XCTAssertFalse(LookOnce.reached(url(2), before: url(1), after: url(1)?.absoluteString))
    }

    func testChangedLinkWarningNeedsANewPageOnAnotherHost() throws {
        let target = try XCTUnwrap(url(2))
        let other = URL(string: "https://other.example/article")
        XCTAssertEqual(LookOnce.changedHost(intended: target, before: url(1), after: other), "“other.example”")
        let long = URL(string: "https://" + String(repeating: "a", count: 58) + ".example")
        XCTAssertEqual(LookOnce.changedHost(intended: target, before: url(1), after: long)?.count, 62)
        XCTAssertNil(LookOnce.changedHost(intended: target, before: other, after: other))
        XCTAssertNil(LookOnce.changedHost(intended: target, before: other, after: url(1)))
    }

    func testNavigationProseAndSamePageNeighbours() throws {
        let point = CGPoint(x: 130, y: 110)
        let tree = walk(page([link("Details"), link("Home", in: at(264, 100))]))
        XCTAssertTrue(tree.ordinary(at: point, refused: nil) { self.url($0 == 2 ? 2 : 1) })
        XCTAssertFalse(tree.ordinary(at: point, refused: nil) { _ in self.url(1) })
        let article = URL(string: "https://example.org/open/post/how-to-run")
        for word in ["open", "copy", "post", "order", "run", "continue"] {
            XCTAssertEqual(LookOnce.harmless(["Article about the \(word) of events"], address: article, refused: nil),
                           !["run", "order"].contains(word))
            XCTAssertTrue(LookOnce.harmless(["Garden"], address: article, refused: nil, surrounding: ["\(word) since yesterday"]))
            XCTAssertFalse(LookOnce.harmless(["Garden"], address: nil, refused: nil, surrounding: [word]))
            XCTAssertFalse(LookOnce.harmless([word], address: article, refused: nil))
        }
        XCTAssertFalse(LookOnce.harmless(["Garden"], address: article, refused: nil, surrounding: ["Buy now"]))
        XCTAssertFalse(LookOnce.harmless(["Run this job in production"], address: article, refused: nil))
        XCTAssertFalse(LookOnce.harmless(["Article about how to delete files"], address: article, refused: nil))
        XCTAssertFalse(LookOnce.harmless(["Details"], address: article, refused: try NSRegularExpression(pattern: "open")))
    }

    func testWrongMiddleIsNotAProvenCover() {
        XCTAssertEqual(NamesDecline.missedMiddle(whole: true, answered: true), .contested)
        XCTAssertEqual(NamesDecline.missedMiddle(whole: false, answered: false), .unreadable)
        XCTAssertTrue(NamesDecline.covered.canReadAgain(scrolled: false))
        XCTAssertFalse(NamesDecline.covered.canReadAgain(scrolled: true))
    }

    func testPointerSlackAndClickThrough() {
        let start = CGPoint.zero
        XCTAssertTrue(LookOnce.pointer(from: start, now: CGPoint(x: 4, y: 0), ours: nil))
        XCTAssertFalse(LookOnce.pointer(from: start, now: CGPoint(x: 5, y: 0), ours: nil))
        XCTAssertTrue(LookOnce.pointer(from: start, now: CGPoint(x: 100, y: 0), ours: CGPoint(x: 100, y: 0)))
        XCTAssertTrue(LookOnce.receives(top: 9, expected: 2, other: nil))
        XCTAssertFalse(LookOnce.receives(top: 9, expected: 2, other: 9))
    }

    func testNoAnswerAndClock() {
        XCTAssertTrue(LookOnce.needsHover(answered: false, age: .milliseconds(501)))
        XCTAssertFalse(LookOnce.needsHover(answered: true, age: .seconds(1)))
        XCTAssertFalse(LookOnce.needsHover(answered: false, age: .milliseconds(499)))
        XCTAssertFalse(LookOnce.allowsClock(answered: true, words: ["Garden"], address: nil, refused: nil))
        XCTAssertFalse(LookOnce.allowsClock(answered: false, words: ["Buy"], address: nil, refused: nil))
    }

    func testCarefulOnlyWordsAndInertLinks() {
        for word in "Save Apply Close Block Follow Löschen Kaufen Envoyer Payer Eliminar Comprar Enviar Pagar Excluir Cancellare Inviare Verwijderen Afmelden".split(separator: " ") {
            XCTAssertFalse(LookOnce.harmless([String(word)], address: nil, refused: nil), String(word))
        }
        for url in ["https://example.org/#", "javascript:void(0)", "#"] {
            XCTAssertFalse(LookOnce.harmless(["Details"], address: URL(string: url), refused: nil))
        }
    }

    private func url(_ index: Int) -> URL? { URL(string: index == 1 ? "https://example.org/" : "https://example.org/link") }

    func testNearbyRiskIncludesUnnamedActions() {
        let point = CGPoint(x: 130, y: 110)
        for other in [Item("AXButton", ["Buy"], in: at(100, 142)), Item("AXButton", in: at(276, 100)),
                      Item("AXGroup", ["Delete"], in: at(272, 100))] {
            other.node.presses = true
            XCTAssertFalse(walk(page([link("Details"), other])).ordinary(at: point, refused: nil, address: url))
        }
        XCTAssertTrue(walk(page([link("Details"), Item("AXButton", in: at(277, 100))])).ordinary(at: point, refused: nil, address: url))
    }

    func testOnlyPlainUnansweredLeftClicksCanSkipHover() {
        for mask in 0..<128 {
            let eligible = LookOnce.eligible(careful: mask & 1 != 0, answered: mask & 2 != 0,
                menu: mask & 4 != 0, dialog: mask & 8 != 0, button: mask & 16 == 0 ? 1 : 4,
                count: mask & 32 == 0 ? 1 : 2, named: mask & 64 == 0)
            XCTAssertEqual(eligible, mask == 0)
        }
    }

    func testLookOnceChecksWordsAddressesAndNeighbours() throws {
        let rule = try NSRegularExpression(pattern: "(?i)envoyer")
        let point = CGPoint(x: 130, y: 110)
        let labels = ["290 comments", "Settings", "Details", "Appearance", "Volume", "Captions", "Bookmarks", "Notes", "Home", "Search"]
        let quick = labels.filter { label in
            walk(page([link(label), link("Send", in: at(280, 100))])).ordinary(at: point, refused: rule, address: url)
        }
        XCTAssertEqual(quick.count, labels.count)
        for word in ["Buy", "Delete", "Post", "Approve", "Envoyer"] {
            XCTAssertFalse(walk(page([link("Details"), link(word, in: at(264, 100))])).ordinary(at: point, refused: rule, address: url))
            XCTAssertFalse(LookOnce.harmless([word], address: nil, refused: rule))
        }
        XCTAssertFalse(LookOnce.harmless([], address: nil, refused: nil))
        XCTAssertFalse(LookOnce.harmless(["Details"], address: URL(string: "https://example.org/%64elete_account"), refused: nil))
        XCTAssertFalse(walk(page([Item("AXTextField", ["Card"], subrole: "AXSecureTextField")])).ordinary(at: point, refused: nil) { _ in nil })
    }

    func testNativeFinderItemSidebarAndToolbar() {
        let point = CGPoint(x: 130, y: 110)
        let items = [Item("AXImage", ["Garden"]), Item("AXGroup", ["Garden"]), Item("AXRow", ["Garden"]),
                     Item("AXCell", holds: [Item("AXStaticText", ["Garden"])]), Item("AXButton", ["Garden"]),
                     Item("AXToolbar", holds: [Item("AXButton", ["Garden"])])]
        for item in items {
            let tree = walk([Item("AXWindow", in: display, holds: [item])])
            XCTAssertTrue(tree.ordinary(at: point, refused: nil, address: url), item.node.role)
        }
        let icon = Item("AXImage", ["Garden"], in: at(100, 60, 50, 40))
        let icons = walk([Item("AXWindow", in: display, holds: [icon])])
        XCTAssertTrue(icons.ordinary(at: point, nativeHit: 1, refused: nil, address: url))
        XCTAssertFalse(icons.ordinary(at: point, refused: nil, address: url))
        for role in ["AXTextArea", "AXTextField", "AXMenuButton", "AXPopUpButton"] {
            let tree = walk([Item("AXWindow", in: display, holds: [Item(role, ["Garden"])])])
            XCTAssertFalse(tree.ordinary(at: point, refused: nil, address: url), role)
        }
    }

    func testOnlyNamedOutlineCellsMayRepresentFolderCaptions() {
        let point = CGPoint(x: 130, y: 110)
        for secure in [false, true] {
            let field = Item("AXTextField", subrole: secure ? "AXSecureTextField" : "")
            let cell = Item("AXCell", ["Orchard, No notes"], holds: [field])
            for container in ["AXOutline", "AXTable"] {
                let tree = walk([Item(container, holds: [cell])])
                XCTAssertEqual(tree.ordinary(at: point, nativeHit: 1, refused: nil, address: url), container == "AXOutline" && !secure)
                XCTAssertFalse(tree.ordinary(at: point, refused: nil, address: url))
            }
        }
    }

    func testEverydayLists() {
        // Ten rows per layout. The table's second action is just 12 pt from Delete.
        let layouts = [("Project update", "Star", "Delete", 760), ("Details", "Reviews", "Buy", 640),
                       ("Appearance", "Options", "Apply", 700), ("Profile", "View", "Delete", 512),
                       ("Issue", "Comments", "Close", 710), ("Result", "Preview", "Send", 660)]
        var quick = 0
        for (title, action, danger, x) in layouts {
            let rows = (0..<10).map { i -> Item in
                let y = Double(75 + i * 55)
                return Item("AXRow", in: at(30, y, 850, 48), holds: [
                    link("\(title) \(i)", in: at(56, y + 6, 260, 24)),
                    Item("AXButton", [action], in: at(400, y, 100, 32)),
                    Item("AXButton", [danger], in: at(Double(x), y, 90, 32))])
            }
            let tree = walk(page(rows))
            for i in 0..<10 {
                for column in [100, 440] {
                    let point = CGPoint(x: column, y: 90 + i * 55)
                    let fast = tree.ordinary(at: point, refused: nil, address: url)
                    XCTAssertEqual(fast, column != 440 || x != 512, title)
                    if fast { quick += 1 }
                }
            }
        }
        XCTAssertEqual(quick, 110)
    }

    @MainActor func testMovingPictureIsNotProofOfAReaction() async throws {
        let frame = Framebuffer(width: 40, height: 40)
        let result = try await ClickEffect.watchOnce(before: frame, x: 10, y: 10, scale: 1, ignoringTop: 0,
            look: { Framebuffer(width: 80, height: 40) }, click: {}, elsewhere: { false })
        XCTAssertNil(result)
    }

    @MainActor func testOneLookNeverRetriesAnUnprovenPress() async throws {
        let frame = Framebuffer(width: 40, height: 40)
        var count = 0
        let result = try await ClickEffect.watchOnce(before: frame, x: 10, y: 10, scale: 1, ignoringTop: 0,
            look: { XCTAssertEqual(count, 1); return frame }, click: { count += 1 }, elsewhere: { false })
        XCTAssertEqual(result, false)
        XCTAssertEqual(count, 1)
    }

    // MARK: The tree

    func testTheOnlyLinkThatHasTheWordsIsCertain() throws {
        let tree = walk(page([link("Billing and licensing", shows: "Billing and licensing"), link("Emails", shows: "Emails", in: at(100, 200))]))
        let found = try target("billing", tree)
        XCTAssertEqual(tree.nodes[found.control].role, "AXLink")
        XCTAssertEqual(found.box, at(100, 100))
        XCTAssertEqual(found.point, CGPoint(x: 180, y: 115))
        XCTAssertFalse(found.wordless)
        XCTAssertEqual(why("licen", tree), .noName)
    }

    func testTheWordsAnywhereElseLeaveItToTheScreen() {
        let one = link("Billing and licensing")
        let others = [
            link("Billing", in: at(100, 200)), Item("AXHeading", ["Billing"], in: at(100, 200)),
            Item("AXStaticText", ["See billing below"], in: at(100, 200)), Item("AXButton", ["Edit"], help: "Billing", in: at(100, 200)),
            Item("AXImage", ["Billing"], in: at(100, 200)), link("Billing", in: at(100, 200), enabled: false),
        ]
        // No text leaf or title to confirm the link's name.
        for other in others { XCTAssertNotNil(why("billing", walk(page([one, other]))), other.node.role) }
        XCTAssertEqual(why("billing", walk(page([one, link("Billing plans", in: at(100, 200))]))), .several)
        XCTAssertEqual(why("billing", walk(page([one], beside: [Item("AXRadioButton", ["Billing tab"], in: at(100, 20))]))), .several)
        XCTAssertEqual(why("billing", walk(page([one], title: "Billing"))), .several)
        // Another window of the app.
        XCTAssertEqual(why("billing", walk(page([one]) + page([link("Billing plans", in: at(100, 200))]))), .several)
        // Nobody sees it there.
        XCTAssertNil(why("billing", walk(page([one, link("Billing", in: at(100, 2000))]))))
    }

    func testOnlyWholeVisibleControlBeatsLongerPhrasesOnItsPage() throws {
        let exact = link("Comments", shows: "comments")
        let longer = link("47 comments", shows: "47 comments", in: at(100, 200))
        let tree = walk(page([exact, longer, Item("AXStaticText", ["some comments here"])]))
        XCTAssertEqual(tree.rivals("comments"), [])
        XCTAssertEqual(walk(page([exact, Item("AXHeading", ["comments"])])).rivals("comments"), [])
        XCTAssertEqual(walk(page([exact, exact])).rivals("comments").count, 2)
        // A menu and a link of one name: the screen tells, as ever.
        XCTAssertEqual(walk(page([exact, Item("AXButton", ["Comments"], in: at(100, 300))])).rivals("comments"), [])
        let chosen = try target("comments", tree)
        XCTAssertTrue(chosen.requiresWhole)
        XCTAssertTrue(walk([exact]).stands(chosen, "comments"))
        XCTAssertFalse(walk([link("Comments", shows: "comments", in: at(101, 100))]).stands(chosen, "comments"))
        XCTAssertFalse(walk([link("Comments", shows: "account")]).stands(chosen, "comments"))
        let hidden = link("Comments", shows: "comments", in: at(100, 2000))
        XCTAssertEqual(try target("comments", walk(page([hidden, exact, longer]))).box, chosen.box)
        let chrome = Item("AXButton", ["New Tab"], in: at(100, 20))
        XCTAssertTrue(try target("new", walk(page([link("new", shows: "new")], beside: [chrome]))).requiresWhole)
        XCTAssertFalse(try target("47 comments", tree).requiresWhole)
        for other in [exact, Item("AXHeading", ["comments"]), Item("AXStaticText", ["comments"]),
                      link("comments", enabled: false)] {
            XCTAssertEqual(why("comments", walk(page([exact, longer, other]))), .several)
        }
        for bad in [link("comments", shows: "other"), link("comments archive", shows: "comments"),
                    link("comments"), link("", help: "comments")] {
            XCTAssertNotNil(why("comments", walk(page([bad, longer]))))
        }
        XCTAssertEqual(why("comments", walk(page([exact]) + page([longer]))), .several)
    }

    func testIsolatingTheLabelKeepsItsEdgesButCannotHideChangeBesideIt() throws {
        let mark = at(419, 119, 1, 1), beside = at(421, 119, 1, 1)
        let first = picture([mark, beside])
        let isolated = try XCTUnwrap(NamesFirst.isolated(box, in: first))
        XCTAssertEqual(isolated.pixels, picture([mark]).pixels)
        XCTAssertNil(NamesFirst.isolated(at(-1, 0), in: first))
        XCTAssertTrue(NamesFirst.unchangedBeside(box, before: first, after: picture([beside])))
        XCTAssertTrue(NamesFirst.unchangedBeside(box, before: first, after: picture([mark, beside, at(10, 20)])))
        XCTAssertFalse(NamesFirst.unchangedBeside(box, before: first, after: isolated))
        XCTAssertFalse(NamesFirst.unchangedBeside(box, before: first, after: Framebuffer()))
    }

    func testWholeNameRequiresWholeDrawing() {
        func check(_ lines: [OCRLine]) -> NamesDecline? {
            NamesFirst.doubts("comments", lines: lines, picture: picture([at(150, 80, 80, 20)]), box: box,
                              scale: 2, wordless: true, requiresWhole: true)
        }
        XCTAssertNil(check([line("Comments")]))
        XCTAssertEqual(check([line("47 comments")]), .otherWords)
        XCTAssertEqual(check([line("comments"), line("details", x: 245)]), .otherWords)
        XCTAssertEqual(check([line("Delete comments")]), .risky)
        XCTAssertEqual(check([]), .unread)
    }

    func testOnlyATreeThatIsWholeAndLoadedCounts() {
        let items = page([link("Billing")])
        XCTAssertNil(why("billing", walk(items)))
        XCTAssertEqual(why("billing", walk(items, limit: 2)), .cutShort)
        XCTAssertEqual(why("billing", walk(items), loaded: false), .loading)
        XCTAssertEqual(why("billing", walk(page([]))), .loading)
        XCTAssertEqual(why("billing", walk(page([link("Billing"), Item("AXRow", in: at(100, 200, 100, 0))]))), .cutShort)
    }

    func testTurnedOffPartlyHiddenOrRiskyIsNotCertain() {
        XCTAssertEqual(why("billing", walk(page([link("Billing", enabled: false)]))), .disabled)
        XCTAssertEqual(why("billing", walk(page([link("Billing", in: at(100, 685))]))), .partShown)
        XCTAssertEqual(why("billing", walk(page([link("Billing", in: at(100, 100, 300, 300))]))), .size)
        XCTAssertEqual(why("billing", walk(page([link("Delete billing")]))), .risky)
        XCTAssertEqual(why("billing", walk(page([link("Billing", shows: "Delete it")]))), .risky)
        XCTAssertEqual(why("billing", walk(page([link("Billing", help: "Cancel your subscription")]))), .risky)
        XCTAssertNil(why("delete billing", walk(page([link("Delete billing")]))))
    }

    func testOnlyALoneExactLabelCanStandForARow() throws {
        let text = Item("AXStaticText", ["Billing"])
        let cell = Item("AXCell", holds: [text])
        let row = Item("AXRow", in: at(100, 100, 500), holds: [cell])
        for item in [text, cell, row] {
            let found = try target("billing", walk(page([item])))
            XCTAssertTrue(found.requiresLabel)
            XCTAssertFalse(found.wordless)
            XCTAssertEqual(found.point.x, 180)
            XCTAssertEqual(found.box, item.node.frame)
        }
        let risky = Item("AXRow", help: "Delete", holds: [cell])
        XCTAssertEqual(why("billing", walk(page([risky]))), .risky)
        for other in [Item("AXStaticText", ["Delete"]), Item("AXCell", ["Billing"]), link("Edit")] {
            XCTAssertNotNil(why("billing", walk(page([Item("AXRow", holds: [cell, other])]))))
        }
        XCTAssertNotNil(why("billing", walk(page([Item("AXHeading", holds: [text])]))))
        XCTAssertNotNil(why("billing", walk(page([Item("AXCell", holds: [Item("AXStaticText", ["Billing details"])])]))))
    }

    func testInvoiceRowChecksOtherCellsButAimsOnlyAtTheText() throws {
        let query = "invoice 1042"
        func row(_ other: Item, x: Double = 120) -> Item {
            let leaf = Item("AXStaticText", [query], in: at(x, 100, 100))
            return Item("AXRow", in: at(100, 100, 600), holds: [
                Item("AXCell", holds: [leaf]), Item("AXCell", in: at(300, 100), holds: [other]),
                Item("AXCell", in: at(500, 100), holds: [Item("AXStaticText", ["Paid"], in: at(500, 100))]),
            ])
        }
        let amount = Item("AXStaticText", ["$108"], in: at(300, 100))
        let chosen = try target(query, walk(page([row(amount)])))
        XCTAssertEqual(chosen.point, CGPoint(x: 170, y: 115))
        XCTAssertEqual(chosen.box.width, 600)
        XCTAssertTrue(walk([row(amount)]).stands(chosen, query))
        XCTAssertFalse(walk([row(amount, x: 190)]).stands(chosen, query))
        for role in ["AXLink", "AXButton", "AXCheckBox", "AXTextField", "AXGroup"] {
            let changed = row(Item(role, ["$108"]))
            XCTAssertNotNil(why(query, walk(page([changed]))))
            XCTAssertFalse(walk([changed]).stands(chosen, query))
        }
        XCTAssertEqual(why(query, walk(page([row(Item("AXStaticText", ["$108"], help: "Delete"))]))), .risky)
        XCTAssertNotNil(why(query, walk(page([row(Item("AXStaticText", ["Old invoice 1042"]))]))))
    }

    func testCertainNameStillReadsWholePictureOnceBeforeGivingUpOnWords() async throws {
        var reads = 0
        let picture = Framebuffer(width: 10, height: 10)
        let result = try await VNCBatchRunner.resolveSays(
            query: "billing", frame: picture, previousFrame: nil,
            recognize: { _ in reads += 1; return [] }, refresh: { XCTFail("should check names now"); return picture }, certainName: true)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(result.decision, .none)
    }

    func testFieldsBareRowsMenusAndWhatIsNotOnAPageAreLeft() {
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXRow", "AXCell", "AXGroup", "AXMenuItem", "AXSlider"] {
            XCTAssertNotNil(why("billing", walk(page([Item(role, ["Billing"])]))), role)
        }
        XCTAssertNotNil(why("billing", walk(page([Item("AXButton", ["Billing"], subrole: "AXSecureTextField")]))))
        XCTAssertEqual(why("billing", walk(page([Item("AXGroup")], beside: [Item("AXButton", ["Billing"], in: at(100, 20))]))), .notOnPage)
        let menu = Item("AXMenu", in: at(300, 300), holds: [Item("AXMenuItem", ["Copy"], in: at(300, 300))])
        XCTAssertEqual(why("billing", walk(page([link("Billing"), menu]))), .menu)
        XCTAssertEqual(why("billing", walk(page([link("Billing")], beside: [Item("AXSheet", in: at(200, 200))]))), .dialog)
        // A control in a control.
        let nested = Item("AXButton", ["Billing"], holds: [link("More", in: at(200, 105, 30, 20))])
        XCTAssertEqual(why("billing", walk(page([nested]))), .kind)
    }

    func testAnIconHasNoText() throws {
        let icon = Item("AXButton", ["Open menu"], in: at(100, 100, 32, 32), holds: [Item("AXImage", in: at(108, 108, 16, 16))])
        XCTAssertTrue(try target("open menu", walk(page([icon]))).wordless)
        XCTAssertFalse(try target("open menu", walk(page([link("Open menu", shows: "Menu")]))).wordless)
    }

    // MARK: Read again with the mouse there

    func testItMustStillBeTheSameInTheSamePlace() throws {
        let found = try target("billing", walk(page([link("Billing", shows: "Billing")])))
        XCTAssertTrue(walk([link("Billing", shows: "Billing")]).stands(found, "billing"))
        // Lifted by a hover.
        XCTAssertTrue(walk([link("Billing", shows: "Billing", in: at(100, 97))]).stands(found, "billing"))
        let others = [
            link("Billing", shows: "Billing", in: at(100, 120)), link("Billing", shows: "Delete"), link("Billing plans", shows: "Billing"),
            link("Billing", shows: "Billing", enabled: false), link("Billing", shows: "Billing", help: "Sends it"),
            Item("AXButton", ["Billing"], holds: [Item("AXStaticText", ["Billing"])]),
        ]
        for now in others { XCTAssertFalse(walk([now]).stands(found, "billing")) }
        XCTAssertFalse(walk([link("Billing", shows: "Billing")], limit: 1).stands(found, "billing"))
        XCTAssertFalse(NamedTree().stands(found, "billing"))
    }

    func testBoldLinkStillStandsButCannotChangeRowsOrWords() throws {
        let name = "Billing and licensing"
        let found = try target("billing", walk(page([link(name, shows: name)])))
        for width in [148.0, 172.0] {
            XCTAssertTrue(walk([link(name, shows: name, in: at(100, 100, width))]).stands(found, "billing"))
        }
        for box in [at(100, 100, 177), at(108, 100, 172), at(100, 92, 172), at(100, 108, 172)] {
            XCTAssertFalse(walk([link(name, shows: name, in: box)]).stands(found, "billing"))
        }
        XCTAssertFalse(walk([link(name, shows: "Other", in: at(100, 100, 172))]).stands(found, "billing"))
    }

    // MARK: Other windows

    func testOnlyWindowsBehindTheOneInFrontAreLeftOut() {
        let front = at(0, 0, 900, 700), panel = at(50, 50, 200, 200), wide = at(500, 0, 800, 700)
        XCTAssertEqual(NamesFirst.uncovered([panel], by: front, stack: [front, panel]), [])
        XCTAssertEqual(NamesFirst.uncovered([panel], by: front, stack: [panel, front]), [0])
        XCTAssertEqual(NamesFirst.uncovered([wide, panel], by: front, stack: [front, wide, panel]), [0])
        XCTAssertEqual(NamesFirst.uncovered([front], by: front, stack: [front, front]), [])
        // Not known to be behind it.
        XCTAssertEqual(NamesFirst.uncovered([panel], by: front, stack: [front]), [0])
        XCTAssertEqual(NamesFirst.uncovered([panel], by: front, stack: [panel]), [0])
        XCTAssertEqual(NamesFirst.uncovered([.null], by: front, stack: [front]), [0])
    }

    // MARK: What is drawn

    private let box = CGRect(x: 100, y: 60, width: 320, height: 60)

    /// White, with these marks in black.
    private func picture(_ marks: [CGRect]) -> Framebuffer {
        var frame = Framebuffer(width: 600, height: 200)
        frame.putImage(x: 0, y: 0, width: 600, height: 200, pixels: [UInt32](repeating: 0xFFFF_FFFF, count: 120_000))
        for mark in marks {
            let (width, height) = (Int(mark.width), Int(mark.height))
            frame.putImage(x: Int(mark.minX), y: Int(mark.minY), width: width, height: height,
                           pixels: [UInt32](repeating: 0xFF00_0000, count: width * height))
        }
        return frame
    }

    /// Words of 10 pixels a letter.
    private func line(_ text: String, x: Int = 150, y: Int = 76, confidence: Double = 1) -> OCRLine {
        var words: [OCRWord] = []
        var left = x
        for word in text.split(separator: " ") {
            words.append(OCRWord(text: String(word), confidence: 1, x: left, y: y, w: word.count * 10, h: 28))
            left += word.count * 10 + 10
        }
        return OCRLine(text: text, confidence: confidence, x: x, y: y, w: left - 10 - x, h: 28, words: words)
    }

    private func doubts(_ lines: [OCRLine], marks: [CGRect] = [], on box: CGRect? = nil, wordless: Bool = false) -> NamesDecline? {
        let ink = lines.map { CGRect(x: $0.x, y: $0.y + 4, width: $0.w, height: 20) }
        return NamesFirst.doubts("billing", lines: lines, picture: picture(ink + marks), box: box ?? self.box, scale: 2, wordless: wordless)
    }

    func testRowLabelMustBeDrawnExactlyOnceAtThePointWithoutOtherRisks() {
        func check(_ lines: [OCRLine]) -> NamesDecline? {
            NamesFirst.doubts("billing", lines: lines, picture: picture([at(150, 80, 70, 20)]), box: box,
                              scale: 2, wordless: false, labelPoint: CGPoint(x: 180, y: 90))
        }
        XCTAssertNil(check([line("Billing")]))
        XCTAssertEqual(check([line("Billing", x: 250)]), .unread)
        XCTAssertEqual(check([line("Billing details")]), .unread)
        XCTAssertEqual(check([line("Billing"), line("Billing", x: 250)]), .unread)
        XCTAssertEqual(check([line("Billing"), line("Delete", x: 250, confidence: 0.3)]), .risky)
    }

    func testOverflowingTextInTheLinkItselfStopsEvenTheWholeScreenFallback() {
        let cancel = Item("AXStaticText", ["Cancel"], in: at(30, 100, 60))
        let exact = Item("AXLink", ["Billing"], holds: [Item("AXStaticText", ["Billing"]), Item("AXGroup", holds: [cancel])])
        let tree = walk(page([exact, link("Billing archive", in: at(100, 200))]))
        XCTAssertEqual(why("billing", tree), .contested)
    }

    func testOnlyOtherPageElementsCanAccountForDrawingBesideTheLink() throws {
        let exact = Item("AXLink", ["Billing"], holds: [Item("AXStaticText", ["Billing"])])
        let separator = Item("AXStaticText", [" | "], in: at(259, 100, 11))
        let tree = walk(page([exact, separator, link("Billing archive", in: at(270, 100))]))
        let chosen = try target("billing", tree)
        let known = tree.neighbours(of: chosen)
        XCTAssertEqual(known, [separator.node.frame, at(270, 100)])
        func extra(_ marks: [CGRect]) -> Bool {
            NamesFirst.unexplained(beside: chosen.box, in: picture(marks), scale: 1, neighbours: known)
        }
        XCTAssertFalse(extra([at(262, 105, 2, 20), at(272, 108, 70, 10)]))
        XCTAssertTrue(extra([at(44, 108, 52, 10)]))
        XCTAssertTrue(extra([at(44, 108, 40, 10)]))
        XCTAssertFalse(extra([at(44, 108, 35, 10)]))
        XCTAssertTrue(NamesFirst.unexplained(beside: chosen.box, in: picture([at(263, 108, 45, 10)]), scale: 1, neighbours: []))
    }

    func testSolidBadgeAroundStatusIsNotAnotherWord() {
        let lines = [line("Billing"), line("Paid", x: 290)]
        let badge = at(280, 63, 60, 54)
        let point = CGPoint(x: 180, y: 90)
        XCTAssertTrue(NamesFirst.missed(lines, in: picture([badge]), box: box, scale: 1))
        XCTAssertFalse(NamesFirst.missed(lines, in: picture([badge]), box: box, scale: 1, label: point))
        XCTAssertTrue(NamesFirst.missed(lines, in: picture([badge, at(350, 78, 60, 20)]), box: box, scale: 1, label: point))
    }

    func testTheWordsMustBeDrawnOnIt() {
        XCTAssertNil(doubts([line("Billing and licensing")]))
        XCTAssertEqual(doubts([line("Next")]), .otherWords)
        XCTAssertEqual(doubts([line("Next")], wordless: true), .otherWords)
        XCTAssertEqual(doubts([line("Delete billing")]), .risky)
        XCTAssertEqual(doubts([line("Billing", y: 60), line("Delete it", y: 92)]), .risky)
        XCTAssertEqual(doubts([line("Billing", confidence: 0.3)]), .unread)
        // Below it, or beside it on the same line.
        XCTAssertEqual(doubts([line("Billing", y: 150)], marks: [CGRect(x: 150, y: 80, width: 60, height: 20)]), .unread)
        XCTAssertEqual(doubts([line("Emails", x: 110), line("Billing", x: 440)]), .otherWords)
    }

    func testOfALineThatGoesOnOnlyTheWordsOnItCount() {
        XCTAssertNil(doubts([line("Billing and more of Delete", x: 280)], on: CGRect(x: 270, y: 60, width: 130, height: 60)))
        XCTAssertEqual(doubts([line("Billing and more", x: 280)], on: CGRect(x: 320, y: 60, width: 130, height: 60)), .unread)
        // No box for a word: it may be on it.
        var broken = line("Billing and more", x: 380)
        broken.words = []
        XCTAssertEqual(doubts([broken]), .unread)
    }

    func testWholeScreenNamedClickChecksOnlyWhatTheControlMayShow() throws {
        func check(_ lines: [OCRLine], _ query: String = "billing") throws {
            _ = try NamesFirst.namedReasons(query, texts: ["Billing"], lines: lines, on: box, refused: nil)
        }
        try check([])
        try check([line("EB")])
        try check([line("Delete"), line("EB")], "delete billing")
        try check([line("EB Delete", x: 390), line("Delete EB", x: 30)])
        try check([line("Delete", y: 120)])
        var missing = line("EB Delete", x: 390)
        missing.words = []
        // A neighbour's box that only grazes it.
        try check([line("Delete", x: 419)])
        try check([line("Delete", y: 119)])
        for lines in [[line("Delete")], [line("Delete", x: 370)], [line("Delete", y: 100, confidence: 0.2)],
                      [line("Delete EB", x: 90)], [missing], [line("Log"), line("Out", y: 105)]] {
            XCTAssertThrowsError(try check(lines)) { XCTAssertTrue($0 is NamedRefusal) }
        }
    }

    func testStrictNamedClickAsksAboutTextAwayFromThePoint() throws {
        let refused = try NSRegularExpression(pattern: "Archive")
        func reasons(_ lines: [OCRLine]) throws -> [String] {
            try NamesFirst.namedReasons("billing", texts: ["Billing"], lines: lines, on: box, refused: refused).compactMap { $0 }
        }
        XCTAssertTrue(try reasons([line("EB Archive", x: 390)]).isEmpty)
        // The agent can ask, so for it the least bit counts.
        XCTAssertFalse(try reasons([line("Archive", x: 419)]).isEmpty)
        XCTAssertTrue(NamedTree.holdsMore("AXRow") && NamedTree.holdsMore("AXCell") && !NamedTree.holdsMore("AXLink"))
        XCTAssertTrue(try reasons([line("EB")]).isEmpty)
        XCTAssertTrue(try reasons([line("Archive", x: 105)]).contains { $0.contains("the text there reads \"Archive\"") })
        XCTAssertTrue(try reasons([line("Delete", x: 105)]).contains { $0.contains("also says \"Delete\"") })
    }

    func testOnlyFirstStepTriesNamesEarlyAndAMissStillPolls() async throws {
        let steps = try VNCBatch.parse(#"[{"action":"click","says":"Billing"}]"#, asciiOnly: false)
        for first in [1, 2] {
            let frame = Framebuffer(width: 600, height: 200)
            var sheet = frame
            sheet.putImage(x: 0, y: 0, width: 600, height: 200, pixels: Array(repeating: 0xFFFFFFFF, count: 120000))
            var events: [String] = []
            let result = try await VNCBatchRunner.run(
                steps: steps, baseline: frame, state: nil, lastPointer: nil, firstNumber: first,
                send: { _, _ in events.append("send") }, refresh: { events.append("poll"); return sheet },
                pace: { _ in }, report: { _ in }, recognize: { $0.pixels == frame.pixels ? [] : [self.line("Billing")] },
                named: { _, _, _ in events.append("name"); return NamedFind(.none) }, certainName: "Billing")
            XCTAssertEqual(result.completed, 1)
            XCTAssertEqual(events, first == 1 ? ["name", "poll", "send"] : ["poll", "send"])
        }
    }

    func testHoverRiskStopsTheBatchWithoutHandingItOn() async throws {
        let frame = Framebuffer(width: 600, height: 200)
        let step = try VNCBatch.parse(#"[{"action":"click","says":"Billing","number":2,"button":"right"}]"#, asciiOnly: false)
        var report: [String] = []
        let result = try await VNCBatchRunner.run(
            steps: step, baseline: frame, state: nil, lastPointer: nil,
            send: { _, _ in
                for text in ["EB", "Delete"] {
                    _ = try NamesFirst.namedReasons("Billing", texts: ["Billing"], lines: [self.line(text)], on: self.box, refused: nil)
                }
                XCTFail("sent a click")
            }, refresh: { frame }, pace: { _ in }, report: { report.append($0) }, recognize: { _ in [] },
            named: { _, _, _ in
                NamedFind(.found(VNCSaysMatch(text: "Billing", exact: true, x: 100, y: 60, w: 320, h: 60,
                                               lineX: 100, lineY: 60, lineW: 320, lineH: 60)))
            })
        XCTAssertFalse(result.unresolved)
        XCTAssertEqual(result.completed, 0)
        XCTAssertEqual(result.stoppedAt, 0)
        XCTAssertTrue(report.last?.hasSuffix("what has that in its name also says \"Delete\"; say its whole name") == true)
    }

    func testTextThatWasMissedIsNoticed() {
        // An icon beside the word, then a word where nothing was read, beside it and below it.
        XCTAssertNil(doubts([line("Billing")], marks: [CGRect(x: 108, y: 74, width: 32, height: 32)]))
        XCTAssertEqual(doubts([line("Billing")], marks: [CGRect(x: 300, y: 80, width: 60, height: 20)]), .unread)
        XCTAssertEqual(doubts([line("Billing")], marks: [CGRect(x: 150, y: 124, width: 60, height: 20)],
                              on: CGRect(x: 100, y: 40, width: 320, height: 120)), .unread)
    }

    func testNoTextIsOnlyRightForAnIcon() {
        let icon = CGRect(x: 100, y: 60, width: 64, height: 64), mark = CGRect(x: 116, y: 76, width: 32, height: 32)
        XCTAssertNil(doubts([], marks: [mark], on: icon, wordless: true))
        XCTAssertEqual(doubts([], marks: [mark], on: icon, wordless: false), .unread)
        XCTAssertEqual(doubts([], marks: [mark], on: CGRect(x: 100, y: 60, width: 110, height: 64), wordless: true), .unread)
        // Nothing is drawn there at all.
        XCTAssertEqual(doubts([], on: icon, wordless: true), .covered)
    }

    func testOnlyAWordlessIconCanReadAsAStrayMark() {
        let icon = at(100, 60, 96, 80)
        for (text, confidence) in [("O", 1.0), (".", 0.2), ("oo", 0.3), ("(•)", 0.4)] {
            let mark = line(text, x: 125, confidence: confidence)
            XCTAssertNil(doubts([mark], on: icon, wordless: true), text)
            XCTAssertNotNil(doubts([mark], on: icon), text)
            XCTAssertNotNil(doubts([mark], on: at(100, 60, 130, 130), wordless: true), text)
            XCTAssertNotNil(doubts([mark], on: at(100, 60, 125, 60), wordless: true), text)
        }
        // Something as wide as a word beside the letter, or below it, that was not read.
        let letter = OCRLine(text: "O", confidence: 1, x: 106, y: 66, w: 20, h: 20)
        XCTAssertNil(doubts([letter], marks: [at(108, 68, 16, 16)], on: icon, wordless: true))
        XCTAssertEqual(doubts([letter], marks: [at(108, 68, 16, 16), at(112, 110, 60, 14)], on: icon, wordless: true), .unread)
        let dot = line(".", x: 125, confidence: 0.2)
        XCTAssertNotNil(doubts([dot, line("Next", x: 140)], on: icon, wordless: true))
        XCTAssertNotNil(doubts([line(".....", x: 125, confidence: 0.2)], on: icon, wordless: true))
        XCTAssertNil(doubts([line("oo", x: 185, confidence: 0.2)], on: icon, wordless: true))
        XCTAssertNotNil(doubts([line("oo", x: 187, confidence: 0.2)], on: icon, wordless: true))
    }

    func testOnlyAnIconCanHaveAnOversizedDrawingCentredOnIt() {
        let icon = at(100, 60, 48, 48)
        func reading(_ text: String, confidence: Double = 0.2, x: Int = 90) -> OCRLine {
            OCRLine(text: text, confidence: confidence, x: x, y: 50, w: 68, h: 68)
        }
        let mark = reading("O")
        let ink = [at(104, 64, 40, 40)]
        func check(_ line: OCRLine, wordless: Bool = true) -> NamesDecline? {
            NamesFirst.doubts("billing", lines: [line], picture: picture(ink), box: icon, scale: 2, wordless: wordless)
        }
        XCTAssertNil(check(mark))
        XCTAssertNil(check(reading("O", confidence: 1)))
        XCTAssertEqual(check(mark, wordless: false), .unread)
        XCTAssertEqual(check(reading("O", x: 115)), .unread)
        XCTAssertEqual(check(reading("Go", confidence: 1)), .unread)
        XCTAssertEqual(check(reading("Next")), .unread)
        XCTAssertEqual(check(reading("Delete")), .unread)
        XCTAssertEqual(check(reading("OK")), .risky)
    }

    func testIconCannotHideOtherWordsOrRisks() {
        let icon = at(100, 60, 96, 80)
        for text in ["Go", "Next"] {
            XCTAssertEqual(doubts([line(text, x: 115)], on: icon, wordless: true), .otherWords)
        }
        for text in ["New", "Next"] {
            XCTAssertEqual(doubts([line(text, x: 115, confidence: 0.3)], on: icon, wordless: true), .unread)
        }
        for text in ["OK", "Pay", "Delete"] {
            for confidence in [0.2, 1.0] {
                XCTAssertEqual(doubts([line(text, x: 115, confidence: confidence)], on: icon, wordless: true), .risky, text)
            }
        }
    }

    func testTheSmallPictureIsNeverLowAndStaysInside() throws {
        let boxes = [CGRect(x: 401, y: 501, width: 100, height: 40), CGRect(x: 0, y: 0, width: 60, height: 30),
                     CGRect(x: 1900, y: 1560, width: 100, height: 40), CGRect(x: 0, y: 700, width: 2000, height: 300)]
        for box in boxes {
            let areas = try XCTUnwrap(NamesFirst.areas(of: box, scale: 2, width: 2000, height: 1600))
            let small = areas.small
            XCTAssertTrue(small.inside(width: 2000, height: 1600))
            XCTAssertGreaterThanOrEqual(small.height, 160)
            XCTAssertTrue(CGRect(x: small.x, y: small.y, width: small.width, height: small.height).contains(box))
            XCTAssertEqual([small.x % 2, small.y % 2, small.width % 2, small.height % 2], [0, 0, 0, 0])
            XCTAssertEqual(areas.strip, Framebuffer.Rect(x: 0, y: small.y, width: 2000, height: small.height))
        }
        XCTAssertNil(NamesFirst.areas(of: CGRect(x: 1950, y: 0, width: 100, height: 40), scale: 2, width: 2000, height: 1600))
    }

    func testChangesBesideTheSmallPictureAreToldApart() {
        let small = Framebuffer.Rect(x: 100, y: 0, width: 200, height: 200), was = picture([])
        XCTAssertTrue(NamesFirst.alike(was, picture([CGRect(x: 150, y: 50, width: 20, height: 20)]), beside: small))
        XCTAssertFalse(NamesFirst.alike(was, picture([CGRect(x: 90, y: 50, width: 20, height: 20)]), beside: small))
        XCTAssertFalse(NamesFirst.alike(was, picture([CGRect(x: 500, y: 50, width: 20, height: 20)]), beside: small))
        XCTAssertTrue(NamesFirst.alike(was, was, beside: Framebuffer.Rect(x: 0, y: 0, width: 600, height: 200)))
    }

    // MARK: The effect

    func testOnlyTheRemainderOfTheFirstSteadyWaitIsNeeded() {
        let start = ContinuousClock.now
        XCTAssertEqual(ClickEffect.remaining(since: nil, now: start), .milliseconds(100))
        XCTAssertEqual(ClickEffect.remaining(since: start, now: start + .milliseconds(37)), .milliseconds(63))
        XCTAssertEqual(ClickEffect.remaining(since: start, now: start + .milliseconds(120)), .zero)
    }

    private func watch(_ looks: [Framebuffer], first: Framebuffer) async throws -> (changed: Bool?, before: Int) {
        var left = looks
        var seen = 0
        var before = 0
        let changed = try await ClickEffect.watch(
            x: 120, y: 70, first: (first, .now),
            look: {
                seen += 1
                return left.count > 1 ? left.removeFirst() : left[0]
            },
            click: { before = seen })
        return (changed, before)
    }

    func testAPictureTakenWithTheMouseThereIsTheFirstLook() async throws {
        let plain = picture([]), lit = picture([CGRect(x: 100, y: 60, width: 80, height: 20)])
        let still = try await watch([plain], first: plain)
        XCTAssertEqual(still.changed, false)
        XCTAssertEqual(still.before, 1)
        // What lights up late, but before the click, is not the click's doing.
        let hover = try await watch([lit], first: plain)
        XCTAssertEqual(hover.changed, false)
        XCTAssertEqual(hover.before, 2)
        let worked = try await watch([plain, lit], first: plain)
        XCTAssertEqual(worked.changed, true)
    }
}
