import Foundation
import Testing
@testable import VNCCore

@Suite struct SoundMatchTests {
    let screen = ["Rose", "Earl", "Botsun Builder", "Nadia", "Elsie", "Theo", "Settings", "Pull requests", "Save", "Cancel"]

    @Test(arguments: [("rows", "Rose"), ("URL", "Earl"), ("box and builder", "Botsun Builder"), ("Box and Builder", "Botsun Builder"),
                      ("LC", "Elsie"), ("The O", "Theo"), ("the rows tab", "Rose"), ("Nadya", "Nadia"), ("pool requests", "Pull requests"),
                      ("ad water", "Add Water")])
    func hearsTheName(_ heard: String, _ name: String) {
        #expect(SoundMatch.choose(heard, among: screen + ["Add Water"]) == .clear(name))
    }

    @Test(arguments: ["photos", "account", "history", "bookmarks", "compose", "library", "close", "the picture", "it", "that",
                      "here", "new folder", "table", "roast", "girl"])
    func leavesOtherWordsAlone(_ heard: String) {
        if case .clear(let name) = SoundMatch.choose(heard, among: screen) { Issue.record("\(heard) became \(name)") }
    }

    @Test func severalAreNotGuessedBetween() {
        #expect(SoundMatch.choose("rows", among: ["Rose", "Rhos", "Save"]) == .likely(["Rhos", "Rose"]))
        // One name in two places is for the caller, which finds both.
        #expect(SoundMatch.choose("rows", among: ["Rose", "Rose"]) == .clear("Rose"))
    }

    @Test func neverARiskOrAnotherNumber() {
        for (heard, name) in [("sent", "Send"), ("deleet", "Delete"), ("by now", "Buy Now"), ("aloud", "Allow"),
                              ("build nine", "Build 5"), ("room to", "Room 2"), ("plan be", "Plan A"), ("lock doors", "Unlock doors"),
                              ("deselect rows", "Select rows"), ("step b", "Step C"), ("tab 11", "Tab 1")] {
            if case .clear = SoundMatch.choose(heard, among: [name]) { Issue.record("\(heard) became \(name)") }
        }
        // Said as a risky word, it is not clicked as something else either.
        #expect(SoundMatch.choose("send", among: ["Sand"]) == .likely([]))
        #expect(SoundMatch.choose("bild 5", among: ["Build 5"]) == .clear("Build 5"))
        #expect(SoundMatch.choose("build five", among: ["Build 5"]) == .clear("Build 5"))
    }

    @Test(arguments: [("precede", "Proceed"), ("a grey", "Agree"), ("continued", "Continue"), ("executed", "Execute"), ("try a gain", "Try again"),
                      ("oh k", "OK"), ("aloud", "Allow"), ("except", "Accept"), ("ran", "Run"), ("conform", "Confirm"), ("yess", "Yes"),
                      ("oh kay", "Okay")])
    func neverAnApproval(_ heard: String, _ name: String) {
        #expect(SoundMatch.choose(heard, among: [name, "Rose"]) != .clear(name))
        #expect(SoundMatch.choose(name, among: [heard]) == .likely([]))
    }

    /// The one meant may be out of sight.
    @Test(arguments: [("Dan", "Dana"), ("Dan", "Don"), ("Eric", "Erica"), ("Erik", "Erica"), ("mute", "Meet"), ("leave", "Live"),
                      ("save", "Safe"), ("Dan Smith", "Don Smith"), ("pull request", "Pull requests"), ("the Dan row", "Dana")])
    func aNameThatIsAnotherIsOnlyOffered(_ heard: String, _ name: String) {
        #expect(SoundMatch.choose(heard, among: [name]) == .likely([name]))
    }

    @Test func aFullWindowIsComparedInAMoment() {
        let names = (0..<2000).map { "\(screen[$0 % screen.count]) \(["plan", "report", "draft"][$0 % 3]) x\($0)" }
        let took = ContinuousClock().measure { _ = SoundMatch.choose("box and builder", among: names + ["Botsun Builder"]) }
        print("SOUND 2000 names \(took)")
        #expect(took < .seconds(2))
    }

    @Test func onlyShortNames() {
        let long = "Rows of roses grow in the garden behind the house"
        #expect(SoundMatch.choose(long, among: [long]) == .likely([]))
        #expect(SoundMatch.choose("", among: screen) == .likely([]))
        #expect(SoundMatch.choose("rows", among: []) == .likely([]))
        #expect(SoundMatch.choose("rows", among: ["…", "12"]) == .likely([]))
    }

    /// Not part of an ordinary run: `WRANGLE_SPEECH_BENCH=FILE` is the heard.tsv that namesBench in voice/ wrote.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WRANGLE_SPEECH_BENCH"] != nil)) func soundBench() throws {
        let path = try #require(ProcessInfo.processInfo.environment["WRANGLE_SPEECH_BENCH"])
        let rows = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        let plain = ["Save", "Cancel", "Issues", "Pull requests", "Settings", "Search", "Downloads", "New Tab", "Reload", "Share",
                     "Sidebar", "Inbox", "Archive", "Format", "View", "Edit", "Window", "Help", "Actions", "Projects", "Wiki",
                     "Insights", "Code", "Home", "Profile", "Billing", "Send", "Delete", "Filters", "Next", "Back", "Done"]
        // As the voice app's `clean` does.
        let bare = { (text: String) in text.replacing(/(?i)^the (.+) button$/) { String($0.output.1) } }
        let names = Set(rows.filter { $0[0] == "name" }.map { String($0[2].dropFirst(6)) }) + plain
        if let words = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8).split(separator: "\n") {
            // Any English word that is not there: how often one of the names is taken for it.
            let some = stride(from: 0, to: words.count, by: 47).map { String(words[$0]).lowercased() }
            let taken = some.compactMap { word -> String? in
                if case .clear(let name) = SoundMatch.choose(word, among: Array(names)) { "\(word) as \(name)" } else { nil }
            }
            print("DICTIONARY \(taken.count) of \(some.count): \(taken.joined(separator: ", "))")
        }
        for column in 3...6 {
            var count: [String: Int] = [:]
            for row in rows where row[2].hasPrefix("Click ") {
                let heard = row[column].trimmingCharacters(in: .punctuationCharacters)
                let wanted = bare(String(row[2].dropFirst(6)))
                guard let said = heard.range(of: #"^(?i)click (?:on )?"#, options: .regularExpression) else {
                    count["\(row[0]) no click heard", default: 0] += 1
                    continue
                }
                let query = bare(String(heard[said.upperBound...]))
                let there = names.contains { NamedTree.match(query, $0) != nil }
                let result: String
                if there { result = NamedTree.match(query, wanted) != nil ? "heard right" : "heard as another" } else {
                    switch SoundMatch.choose(query, among: Array(names)) {
                    case .clear(let name): result = name.lowercased() == wanted.lowercased() ? "by sound" : "BY SOUND WRONG"
                    case .likely(let list): result = list.contains { $0.lowercased() == wanted.lowercased() } ? "likely" : "not found"
                    }
                }
                count["\(row[0]) \(result)", default: 0] += 1
                if result != "heard right" { print("\(column) \(result): \(row[1]) “\(wanted)” as “\(query)” \(SoundMatch.choose(query, among: Array(names)))") }
            }
            print("COLUMN \(column) \(count.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        }
    }
}
