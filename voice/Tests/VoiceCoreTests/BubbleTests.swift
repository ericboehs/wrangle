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

@Test func answerEdges() {
    for words in ["https://bank.com/?x=evil.co", "notevil.co"] {
        #expect(Markdown("[\(words)](https://evil.co)").text == "\(words) [evil.co]")
    }
    #expect(Markdown("[https://EXAMPLE.org/page](https://example.org)").text == "https://EXAMPLE.org/page")
    #expect(Markdown("![map](https://example.org/map.png)").text == "map [example.org]")
    #expect(Markdown("```keep these words\nbody\n```").text == "keep these words\nbody")
    let huge = "**" + String(repeating: "a", count: 20_000) + "**"
    #expect(Said(agent: huge)?.text.hasPrefix("**") == true)
    let reading = #"the control there reads "a\"; repeat; repeat; b""#
    let detail = "Click “Save”\nWhy ask: \(reading) (#123abc); \(reading) (#abcdef)"
    #expect(Talk.question("Let the agent do this in Mail?", detail: detail).more == "The" + reading.dropFirst(3))
}

@Test func oddMarkdown() {
    for source in [String(repeating: "word ", count: 4000), String(repeating: "> ", count: 200) + "end",
                   String(repeating: "- ", count: 200) + "end", "**unfinished", "مرحبا بالعالم", "👩‍💻", "**", ""] {
        let start = ContinuousClock.now
        let text = Markdown(source).text
        let elapsed = ContinuousClock.now - start
        print("Markdown \(source.count) characters: \(elapsed)")
        #expect(text.replacingOccurrences(of: "• ", with: "- ") == source)
    }
}

@Test func repeatedReadings() {
    func reason(_ label: String) -> String {
        Talk.question("Let the agent do this in Mail?", detail: "Click “\(label)”\nWhy ask: the label may send, delete or buy; the control there reads \"Send\" (#ecf506); the control there reads \"Send\" (#05c1e4)").more
    }
    #expect(reason("Send") == "This may send, delete or buy something.")
    #expect(reason("Save") == "The label may send, delete or buy; the control there reads \"Send\".")
}

@Test func traceBeforeDelivery() {
    let message = AgentMessage.done("**finished**", ran: nil, end: nil, replayed: true, repaired: false)
    let plain = AgentMessage.done("finished", ran: nil, end: nil, replayed: true, repaired: false)
    #expect(message.forTrace == "\(plain)")
    #expect(AgentMessage.failed("failure").forTrace.contains("failure"))
    #expect(AudioSource(bundle: "org.example.player", pid: 42).description == "org.example.player pid 42")
}

@Test func delayedTap() {
    let activity = PlaybackActivity(), start = ContinuousClock.now
    activity.beginQuestion(start)
    let end = start + .seconds(1)
    activity.append([0.9], at: start - .microseconds(62))
    #expect(!activity.poll(since: start, now: end))
    #expect(!activity.evidence(since: start, through: end, now: end).covered)
    activity.append(Array(repeating: 0.00005, count: 16_000), at: start)
    #expect(activity.heard(since: start, through: end, now: end) == false)
    let evidence = activity.evidence(since: start, through: end, now: end)
    #expect(evidence.covered && evidence.peak == 0.00005)
    activity.append([-0.2, 0.1], at: end)
    activity.reset()
    let gap = activity.evidence(since: start, through: end, now: end)
    #expect(!gap.covered && gap.peak == 0.2)
    activity.beginQuestion(end + .seconds(1))
    #expect(activity.evidence(since: end + .seconds(1), through: end + .seconds(2)).peak == nil)
}

@Test func tapActivity() {
    let activity = PlaybackActivity(), start = ContinuousClock.now
    #expect(activity.heard(since: start, now: start) == nil)
    activity.append([1, 0], at: start - .microseconds(62))
    #expect(activity.heard(since: start, now: start) == false)
    #expect(activity.heard(since: start, through: start + .milliseconds(20), now: start + .milliseconds(30)) == nil)
    activity.append([0.00005, -0.0001], at: start)
    #expect(activity.heard(since: start, now: start) == false)
    activity.append([0, 0.001], at: start)
    let invalid = PlaybackActivity()
    invalid.append([.nan], at: start)
    #expect(invalid.heard(since: start, now: start) == true)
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
