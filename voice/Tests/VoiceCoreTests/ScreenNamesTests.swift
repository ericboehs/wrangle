import CoreGraphics
import Foundation
import Testing
@testable import VoiceCore

private struct Item {
    let element: ScreenNames.Element
    var value: String?
    var children = [Item]()

    init(_ role: String, _ title: String = "", description: String = "", value: String? = nil, subrole: String = "",
         at y: Double = 10, hidden: Bool = false, _ children: [Item] = []) {
        element = .init(role: role, subrole: subrole, title: title, description: description,
                        frame: CGRect(x: 10, y: y, width: 80, height: 20), hidden: hidden)
        self.value = value
        self.children = children
    }

    init(_ role: String, at y: Double = 10, _ children: [Item]) { self.init(role, "", at: y, children) }
}

private func window(_ children: [Item]) -> Item { Item("AXWindow", "Letter to Rose", children) }

private func names(_ roots: [Item], groups: Bool = true, expired: () -> Bool = { false }, asked: (String) -> Void = { _ in }) -> [String] {
    ScreenNames.names(under: roots, groups: groups, expired: expired, read: { ($0.element, $0.children) },
                      text: { asked($0.value ?? ""); return $0.value })
}

private func text(_ value: String) -> Item { Item("AXStaticText", value: value) }

@Test func namesOfControlsOnly() {
    var asked = [String]()
    let found = names([
        window([
            Item("AXButton", "Save"), Item("AXLink", description: "Issues"), Item("AXButton", [text("Rose")]),
            Item("AXRow", [Item("AXCell", [text("Earl"), text("see you at five")])]),
            Item("AXGroup", "Wrangler"), text("Dear Nadia"), Item("AXTextArea", "Body", [text("my secret plan")]),
            Item("AXTextField", "Name", value: "Theo"), Item("AXTextField", "Password", subrole: "AXSecureTextField"),
            Item("AXButton", "Gone", hidden: true), Item("AXRow", at: 900, [text("Out of sight")]),
        ]),
        Item("AXMenuBar", [Item("AXMenuBarItem", "File", [Item("AXMenu", [Item("AXMenuItem", "Delete")])])]),
    ], asked: { asked.append($0) })
    #expect(found.sorted() == ["Earl", "File", "Issues", "Rose", "Save", "Wrangler"])
    // Neither the document's text nor a field's was even read.
    #expect(asked.sorted() == ["Earl", "Rose"])
}

@Test func aPagesTextIsNotAControl() {
    let page = window([Item("AXWebArea", [
        Item("AXGroup", "Some news"), Item("AXRow", [Item("AXCell", [text("A table")])]), Item("AXLink", [text("Sign up")]),
    ])])
    #expect(names([page]) == ["Sign up"])
    let chat = window([Item("AXGroup", "Yes do it"), Item("AXButton", "Compose")])
    #expect(names([chat], groups: false) == ["Compose"])
    #expect(ScreenNames.hasMessages(app: "Messages", bundle: "com.apple.MobileSMS"))
    #expect(!ScreenNames.hasMessages(app: "Botsun", bundle: "com.example.botsun"))
}

@Test func onlyExactNativeRowsQualifyForGood() {
    let tree = window([Item("AXButton", "Stuff"), Item("AXWebArea", [Item("AXRow", "Point")]),
                       Item("AXRow", [Item("AXCell", [text("Meadow")])])])
    let rows = ScreenNames.names(under: [tree], rowsOnly: true, expired: { false },
                                 read: { ($0.element, $0.children) }, text: { $0.value })
    #expect(rows == ["Meadow"])
}

@Test func aReadingHasItsBounds() {
    let many = window((0..<5000).map { Item("AXButton", "Name\($0)") })
    var read = 0
    _ = ScreenNames.names(under: [many], expired: { false }, read: { read += 1; return ($0.element, $0.children) }, text: { _ in nil })
    #expect(read == ScreenNames.elements)
    var looks = 0
    #expect(names([many], expired: { looks += 1; return looks > 11 }).count == 10)
    #expect(ScreenNames.budget == .milliseconds(150))
    let screen = Vocabulary.screen((0..<400).map { "Zqxv\($0)" } + (0..<400).map { "word\($0)" }) { $0.hasPrefix("word") }
    #expect(screen.unusual.count + screen.ordinary.count == ScreenNames.most)
    #expect(screen.apple.count == Vocabulary.commands.count + Expected.mostForApple)
}

@Test func namesToExpect() {
    let words: Set = ["rose", "earl", "save", "send", "builder", "pull", "request", "new", "folder", "go"]
    let screen = Vocabulary.screen(
        ["Rose", "Botsun Builder", "rose", "Save…", "Send", "Delete", "Allow", "Go", "Pull requests", "A name that is far too long",
         "3 new messages from Rose", "→", "12:30", "Quillfeatherstonehaughsworthington"], isWord: words.contains)
    #expect(screen == Expected(unusual: ["Botsun Builder"], ordinary: ["Rose", "Save", "Pull requests"]))
    // An ordinary word counts only after "click", so "the rows rose" stays as said.
    #expect(!screen.parakeet.contains("Rose") && screen.parakeet.contains("click Rose") && screen.parakeet.contains("Botsun Builder"))
    #expect(Expected().isEmpty && Expected().parakeet.isEmpty)
}

@Test func passwordManagersAreNotRead() {
    for (app, bundle) in [("1Password", "com.1password.1password"), ("Passwords", "com.apple.Passwords"), ("Renamed", "com.bitwarden.desktop"),
                          ("KeePassXC", "x.y"), ("Key-chain Access", "x.y"), ("", "a.b"), ("Name", "")] {
        #expect(!ScreenNames.mayRead(app: app, bundle: bundle), "\(app)")
    }
    #expect(!ScreenNames.mayRead(app: nil, bundle: nil))
    #expect(ScreenNames.mayRead(app: "Safari", bundle: "com.apple.Safari"))
}

@Test func onlyALonePlainClickGoesBySound() throws {
    func plan(_ batch: String, app: String = "Botsun", bundle: String = "x.botsun") throws -> [String] {
        try Plan(request: "r", batch: batch, app: app, bundle: bundle).arguments(allowing: [])
    }
    let click = #"{"action":"click","says":"rows"}"#
    #expect(try plan("[\(click)]") == ["r", "--app", "Botsun", "--require-front", "--by-sound"])
    for batch in ["[\(click),{\"action\":\"type\",\"text\":\"hi\"}]", #"[{"action":"click","says":"rows","number":2}]"#,
                  #"[{"action":"click","says":"rows","button":"right"}]"#, #"[{"action":"click","says":"rows","count":2}]"#,
                  #"[{"action":"click","says":"Send"}]"#, #"[{"action":"click","says":"Paste"}]"#, #"[{"action":"open","app":"Rows"},{"action":"type","text":"hi"}]"#,
                  "[{\"action\":\"hide\",\"app\":\"Rows\"},\(click)]", #"[{"action":"open","url":"https://example.com"}]"#,
                  #"[{"action":"key","key":"super+q"}]"#, #"[{"action":"place","to":"left-half"}]"#,
                  #"[{"action":"type","text":"rows"}]"#, #"[{"action":"key","key":"Return"}]"#] {
        #expect(try !plan(batch).contains("--by-sound"), "\(batch)")
    }
    #expect(try !plan("[\(click)]", app: "1Password", bundle: "com.1password.1password").contains("--by-sound"))
    // Where the label of a group may be a message, groups are left out.
    #expect(try plan("[\(click)]", app: "Messages", bundle: "com.apple.MobileSMS").suffix(2) == ["--no-groups", "--by-sound"])
    #expect(try !plan("[\(click)]").contains("--no-groups"))
    for name in ["Quit", "Clear All", "Archive", "Disable", "Cut", "Paste", "Proceed", "Send"] {
        #expect(Vocabulary.screen([name], isWord: { _ in true }).isEmpty, "\(name)")
    }
    // One app to open or hide, whatever is in front.
    for batch in [#"[{"action":"open","app":"Botswana"}]"#, #"[{"action":"hide","app":"Botswana"}]"#] {
        #expect(try plan(batch).last == "--by-sound")
        let yes = try Plan(request: "r", batch: batch, app: "Botsun", bundle: "x.botsun").arguments(allowing: ["why"])
        #expect(!yes.contains("--by-sound"))
    }
    let asked = try Plan(request: "r", batch: "[\(click)]", app: "Botsun", bundle: "x.botsun").arguments(allowing: ["why"])
    #expect(!asked.contains("--by-sound"))
}

@Test func whatCameOfASound() throws {
    let plan = try Plan(request: "click rows", batch: #"[{"action":"click","says":"rows"}]"#, app: "Botsun")
    let done = "step 1 click \"rows\" at 10,20 ok\nHeard “rows”, clicked “Rose”"
    #expect(plan.report(done) == "✓ Heard “rows”, clicked “Rose”")
    let still = "step 1 click \"rows\" at 10,20 ok, but nothing on the screen changed\nHeard “rows”, clicked “Rose”"
    #expect(plan.report(still).hasSuffix("nothing on the screen changed"))
    let missed = "step 1 click \"rows\" STOPPED\nSounds like: [\"Rose\",\"Rhos\"]"
    #expect(Plan.sounds(missed) == ["Rose", "Rhos"])
    #expect(Plan.failure(missed) == "step 1 click \"rows\" STOPPED\nIt sounds like “Rose”, “Rhos”")
    #expect(Plan.sounds("STOPPED").isEmpty && Plan.failure("STOPPED") == "STOPPED")
    // Names from the screen are not traced.
    for text in [plan.report(done), plan.report(still), Plan.failure(missed), missed] {
        #expect(!Plan.withoutNames(text).contains("Rose"), "\(text)")
    }
    for text in ["step 1 click \"rows\" STOPPED: 2 places say that\n  \"Rose\" at 1,2 3x4\n  1. \"Rose\" at 1,2 3x4",
                 "“Rose” only sounds like what was said, and needs your yes; say its name",
                 "what has that in its name also says \"Rose\"; say its whole name"] {
        #expect(!Plan.withoutNames(text).contains("Rose"), "\(text)")
    }
    let line = AgentReply.request(3, "click rows", app: "Botsun", sounds: ["Rose"]).line
    #expect(line == #"{"app":"Botsun","id":3,"sounds":["Rose"],"text":"click rows","type":"request"}"# + "\n")
    #expect(!AgentReply.request(3, "click rows", app: "Botsun").line.contains("sounds"))
}
