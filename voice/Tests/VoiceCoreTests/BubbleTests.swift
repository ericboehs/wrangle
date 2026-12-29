import AppKit
import Testing
@testable import VoiceCore
@testable import wrangle_voice

@Test func onlyAnswersUseMarkdown() throws {
    let source = "**18 hours ago, on Dec 28 at 6:00 PM**"
    #expect(Said(agent: source)?.text == "18 hours ago, on Dec 28 at 6:00 PM")
    #expect(Said(result: source)?.title == source)
    #expect(Talk.step(source) == source + "…")
    for literal in ["2 * 3 * 4", "snake_case_name", "*.rb", "~/x", "**", "**bold", "<tag>hello</tag>", "```\n**unfinished"] {
        #expect(Said(agent: literal)?.text == literal)
    }
    let paragraph = Array(repeating: "line", count: 42).joined(separator: "\n")
    #expect(Said(agent: "**\(paragraph)**")?.text == brief(paragraph, lines: Said.lines))
    #expect(Said(agent: "a &#x202E; b")?.text == "a &#x202E; b")
    let long = String(repeating: "a", count: 4000)
    #expect(Said(agent: "**\(long)**")?.text == brief(long, characters: Said.characters))
    let answer = Agents.Answer(#"{"kind":"reply","speak":"**Done**"}"#, status: 0, name: "Agent")
    #expect(answer.spoken == "Done")
}

@MainActor @Test func markdownRuns() throws {
    let source = "# Heading\n- *one* ~~old~~ `two`\n12. [**guide**](https://example.org/a)\n```swift\n  a ** b\n```"
    let answer = try #require(Said(agent: source))
    #expect(answer.text == "Heading\n• one old two\n12. guide [example.org]\n  a ** b")
    let markdown = try #require(answer.markdown)
    let text = Panel.styled(markdown, color: .labelColor)
    #expect(text.string == answer.text)
    func attribute(_ key: NSAttributedString.Key, _ word: String) -> Any? {
        text.attribute(key, at: (text.string as NSString).range(of: word).location, effectiveRange: nil)
    }
    #expect(attribute(.link, "guide") == nil)
    #expect((attribute(.paragraphStyle, "one") as? NSParagraphStyle)?.headIndent ?? 0 > 0)
    #expect((attribute(.paragraphStyle, "guide") as? NSParagraphStyle)?.headIndent ?? 0 > 0)
    #expect(attribute(.strikethroughStyle, "old") != nil)
    #expect((attribute(.font, "two") as? NSFont)?.isFixedPitch == true)
    #expect((attribute(.font, "a ** b") as? NSFont)?.isFixedPitch == true)
    #expect(markdown.runs.contains { $0.text == "one" && $0.style.contains(.emphasized) })
    #expect(markdown.runs.contains { $0.text == "Heading" && $0.style.contains(.stronglyEmphasized) })
}

@Test func quotesAndLinks() {
    #expect(Said(agent: "[Example.org](https://example.org/path)")?.text == "Example.org")
    #expect(Said(agent: "› # Title\n› - **item**", quoted: true)?.text == "› Title\n› • item")
    #expect(Said(agent: "**yes**", note: "Click **no**")?.text == "yes\nClick **no**")
    #expect(Said(agent: "**error**", failed: true)?.text == "**error**")
    let label = "**one**; two (#abcdef)"
    let detail = "Click “Save”\nWhy ask: the text there reads \"\(label)\" (#123abc); the text there reads \"\(label)\" (#abcdef)"
    #expect(Talk.question("Let the agent do this in Mail?", detail: detail).more == "The text there reads \"\(label)\"")
}

@Test func repeatedReadings() {
    func reason(_ label: String) -> String {
        Talk.question("Let the agent do this in Mail?", detail: "Click “\(label)”\nWhy ask: the label may send, delete or buy; the control there reads \"Send\" (#ecf506); the control there reads \"Send\" (#05c1e4)").more
    }
    #expect(reason("Send") == "This may send, delete or buy something.")
    #expect(reason("Save") == "The label may send, delete or buy; the control there reads \"Send\".")
}

@Test func tapActivity() {
    let activity = PlaybackActivity(), start = ContinuousClock.now
    #expect(activity.heard(since: start, now: start) == nil)
    activity.append([1, 0], at: start - .microseconds(62))
    #expect(activity.heard(since: start, now: start) == false)
    #expect(activity.heard(since: start, through: start + .milliseconds(20), now: start + .milliseconds(30)) == nil)
    activity.append([0, .leastNonzeroMagnitude], at: start)
    activity.append(Array(repeating: 0, count: 32_000), at: start + .microseconds(125))
    #expect(activity.heard(since: start, now: start + .seconds(2)) == true)
    let next = start + .seconds(1)
    #expect(activity.heard(since: next, now: start + .seconds(2)) == false)
    #expect(activity.heard(since: next, now: start + .seconds(3)) == nil)
    activity.append([0], at: start + .seconds(3))
    #expect(activity.heard(since: next, now: start + .seconds(3)) == nil)
    activity.reset()
    #expect(activity.heard(since: next, now: start + .seconds(3)) == nil)
}

@Test func callOutputNeedsEvidence() {
    let bundle = "com.apple.avconferenced", path = "/usr/libexec/avconferenced"
    for app in ["com.apple.FaceTime", "com.apple.mobilephone", "com.apple.ScreenContinuity"] {
        #expect(Sound.callClient(app))
    }
    #expect(!Sound.callClient("com.apple.FaceTime.FTConversationService"))
    #expect(Sound.displayName(bundle) == "Another app")
    #expect(Sound.displayName(nil) == "Another app")
    #expect(Sound.displayName("Music") == "Music")
    #expect(Sound.call(bundle, path: path, input: false, client: false, heard: false) == .quiet)
    for flag in [true, nil] {
        let expected: Sound = flag == true ? .playing("a call") : .unknown
        #expect(Sound.call(bundle, path: path, input: flag, client: false, heard: false) == expected)
        #expect(Sound.call(bundle, path: path, input: false, client: flag, heard: false) == expected)
        #expect(Sound.call(bundle, path: path, input: false, client: false, heard: flag) == expected)
    }
    #expect(Sound.call(bundle, path: nil, input: false, client: false, heard: false) == .unknown)
    #expect(Sound.call(bundle, path: "/tmp/avconferenced", input: false, client: false, heard: false) == .playing("Another app"))
    #expect(Sound.call("other", path: path, input: false, client: false, heard: false) == .playing("Another app"))
}
