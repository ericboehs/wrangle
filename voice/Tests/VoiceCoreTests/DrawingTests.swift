import CoreGraphics
import Testing
import VoiceCore

private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
/// Where the panel is: under the menu bar, in the middle.
private let panel = CGRect(x: 520, y: 34, width: 400, height: 90)

@Test func drawLines() {
    let line = #"{"type":"draw","marks":[{"shape":"circle","x":10,"y":200,"w":60,"h":20,"label":"1"},"#
        + #"{"shape":"fill","x":1,"y":1,"w":1,"h":1},{"shape":"box","x":0,"y":0,"w":1400,"h":800},"#
        + #"{"shape":"box","x":"1","y":1,"w":1,"h":1},{"shape":"arrow","x":5,"y":5,"w":5,"h":5}]}"#
    #expect(AgentMessage(line) == .draw([Mark(shape: .circle, target: CGRect(x: 10, y: 200, width: 60, height: 20), label: "1"),
                                         Mark(shape: .arrow, target: CGRect(x: 5, y: 5, width: 5, height: 5))]))
    #expect(AgentMessage(#"{"type":"draw"}"#) == .draw([]))
    let many = (0..<9).map { _ in #"{"shape":"box","x":1,"y":1,"w":1,"h":1}"# }.joined(separator: ",")
    guard case let .draw(marks) = AgentMessage(#"{"type":"draw","marks":[\#(many)]}"#) else { Issue.record(); return }
    #expect(marks.count == Drawing.most)
}

@Test func drawLabelsArePlainAndShort() {
    #expect(Drawing.label("1\u{202E}lave\u{200B}\nline\u{0007}") == "1lave line")
    #expect(Drawing.label(String(repeating: "x", count: 40)).count == Drawing.labelLength)
    #expect(Drawing.label("  Font menu  ") == "Font menu")
}

@Test func drawStaysClearOfThePanel() {
    let save = Mark(shape: .circle, target: CGRect(x: 100, y: 400, width: 60, height: 20), label: "here")
    let placed = Drawing.placed([save], screens: [screen], keepOut: panel)
    #expect(placed.count == 1)
    #expect(placed[0].outline.contains(save.target))
    #expect(placed[0].labelFrame.map { $0.minY > placed[0].outline.maxY } == true)
    // On the panel, beside it, or off the screen: not drawn at all.
    for target in [CGRect(x: 700, y: 60, width: 40, height: 14), CGRect(x: 930, y: 60, width: 40, height: 14),
                   CGRect(x: 2000, y: 400, width: 40, height: 14), CGRect(x: 1420, y: 880, width: 40, height: 40)] {
        #expect(Drawing.placed([Mark(shape: .box, target: target)], screens: [screen], keepOut: panel).isEmpty, "\(target)")
    }
}

@Test func drawArrowsPointFromWhereThereIsRoom() {
    let corner = Mark(shape: .arrow, target: CGRect(x: 1360, y: 840, width: 40, height: 20), label: "2")
    let placed = Drawing.placed([corner], screens: [screen], keepOut: panel)
    #expect(placed.count == 1)
    // No room below right, so it comes from above left.
    #expect(placed[0].tail.map { $0.x < 1360 && $0.y < 840 } == true)
    #expect(placed[0].labelFrame.map { screen.contains($0) && !$0.intersects(panel) } == true)
    // Under the panel the arrow cannot come from above: it comes from below.
    let under = Mark(shape: .arrow, target: CGRect(x: 700, y: 170, width: 40, height: 14))
    #expect(Drawing.placed([under], screens: [screen], keepOut: panel).first?.tail.map { $0.y > 184 } == true)
}

@Test func drawGoesOnTheScreenThatHoldsIt() {
    let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
    let mark = Mark(shape: .box, target: CGRect(x: -500, y: 500, width: 40, height: 14))
    #expect(Drawing.placed([mark], screens: [screen, left], keepOut: panel).count == 1)
    #expect(Drawing.placed([mark], screens: [screen], keepOut: panel).isEmpty)
}

@Test func drawWordsKeepFurtherFromThePanelThanLines() {
    // Just under the panel: the circle is drawn, its words only well away, so they cannot read as the panel's.
    let near = Mark(shape: .circle, target: CGRect(x: 600, y: 150, width: 40, height: 14), label: "Tap to allow")
    let placed = Drawing.placed([near], screens: [screen], keepOut: panel)
    #expect(placed.count == 1)
    let words = panel.insetBy(dx: -Drawing.labelMargin, dy: -Drawing.labelMargin)
    #expect(placed.first?.labelFrame.map { !$0.intersects(words) } == true)
    // With no such room at all, the words go.
    let tight = CGRect(x: 0, y: 0, width: 1440, height: 220)
    let alone = Drawing.placed([near], screens: [tight], keepOut: panel)
    #expect(alone.first?.label == "")
    #expect(alone.first?.labelFrame == nil)
    #expect(Drawing.placed([Mark(shape: .label, target: near.target, label: "Allow")], screens: [screen], keepOut: panel).isEmpty)
    // The panel grows over where the mark is: it no longer stays.
    guard let mark = placed.first else { return }
    #expect(Drawing.clear(mark, of: panel))
    #expect(!Drawing.clear(mark, of: panel.insetBy(dx: 0, dy: -40)))
}

@Test func drawLabelsDoNotLandOnEachOther() {
    let bold = Mark(shape: .box, target: CGRect(x: 200, y: 300, width: 20, height: 16), label: "1 Bold")
    let size = Mark(shape: .box, target: CGRect(x: 230, y: 300, width: 20, height: 16), label: "2 Size")
    let placed = Drawing.placed([bold, size], screens: [screen], keepOut: panel)
    #expect(placed.count == 2)
    if let first = placed.first?.labelFrame, let second = placed.last?.labelFrame { #expect(!first.intersects(second)) }
    // A later call keeps clear of what is already drawn.
    let later = Drawing.placed([size], screens: [screen], keepOut: panel, taken: placed.compactMap(\.labelFrame))
    if let label = later.first?.labelFrame, let first = placed.first?.labelFrame { #expect(!label.intersects(first)) }
}
