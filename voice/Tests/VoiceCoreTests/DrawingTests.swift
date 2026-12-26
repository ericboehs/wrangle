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
    guard case let .draw(marks, _) = AgentMessage(#"{"type":"draw","marks":[\#(many)]}"#) else { Issue.record(); return }
    #expect(marks.count == Drawing.most)
}

@Test func drawLabelsAreAStepNumberOrAFewPlainWords() {
    #expect(Drawing.label(" 2 ") == "2")
    #expect(Drawing.label("  Font\nmenu  ") == "Font menu")
    #expect(Drawing.label("Réglages, puis 2.") == "Réglages, puis 2.")
    #expect(Drawing.label(String(repeating: "x", count: Drawing.labelLength)).count == Drawing.labelLength)
    for bad in ["1\u{202E}lave", "a\u{200B}b", "bell\u{0007}", String(repeating: "x", count: Drawing.labelLength + 1),
                "☠ here", "here →", "✓ Allow", "<b>", ""] {
        #expect(Drawing.label(bad) == "", "\(bad)")
    }
}

@Test func drawLinesCarryTheTextToAvoid() {
    let line = #"{"type":"draw","marks":[{"shape":"box","x":1,"y":1,"w":1,"h":1}],"avoid":[[1,2,3,4],[1,"x",3,4],[5]]}"#
    #expect(AgentMessage(line) == .draw([Mark(shape: .box, target: CGRect(x: 1, y: 1, width: 1, height: 1))],
                                        avoid: [CGRect(x: 1, y: 2, width: 3, height: 4)]))
}

/// A label never lands on other text on the screen, so it cannot relabel a neighbouring control.
@Test func drawLabelsKeepOffOtherText() {
    let save = Mark(shape: .box, target: CGRect(x: 600, y: 460, width: 50, height: 20), label: "Cancel")
    let free = Drawing.placed([save], screens: [screen], keepOut: panel)
    guard let spot = free.first?.labelFrame else { Issue.record(); return }
    // A button right where the label would go: the label goes elsewhere.
    let delete = spot.insetBy(dx: 10, dy: 5)
    let placed = Drawing.placed([save], screens: [screen], keepOut: panel, text: [delete])
    #expect(placed.first?.labelFrame.map { !$0.intersects(delete) } == true)
    // Text all around: the box is drawn without its words.
    let around = CGRect(x: 400, y: 380, width: 450, height: 180)
    let crowded = Drawing.placed([save], screens: [screen], keepOut: panel,
                                 text: [CGRect(x: around.minX, y: around.minY, width: around.width, height: 70),
                                        CGRect(x: around.minX, y: 490, width: around.width, height: 70),
                                        CGRect(x: around.minX, y: 450, width: 190, height: 40),
                                        CGRect(x: 660, y: 450, width: 190, height: 40)])
    #expect(crowded.count == 1)
    #expect(crowded.first?.labelFrame == nil)
}

/// A label mark is drawn beside its target, not dropped for overlapping it.
@Test func drawLabelMarksGoBesideTheirTarget() {
    let target = CGRect(x: 100, y: 400, width: 60, height: 20)
    let placed = Drawing.placed([Mark(shape: .label, target: target, label: "2")], screens: [screen], keepOut: panel)
    #expect(placed.count == 1)
    #expect(placed.first?.labelFrame.map { !$0.intersects(target) && $0.minX >= target.maxX } == true)
}

/// The drawing goes before the agent acts, so it never stands in the way of a click; Esc stays the user's when idle.
@Test func drawGoesWhenTheAgentActsAndLeavesEscWhenIdle() {
    #expect(Drawing.clears(step: "Act: click Save"))
    #expect(!Drawing.clears(step: "Looking…"))
    #expect(!Drawing.clears(step: "Drawing…"))
    var session = Session()
    #expect(!Drawing.holdsEscape(session))
    _ = session.toggle()
    #expect(!Drawing.holdsEscape(session))
    _ = session.heard(Heard("open safari", started: .now, ended: .now))
    #expect(Drawing.holdsEscape(session))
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

/// A profile picture at the right edge of a window as wide as the screen: the circle was left out without a word.
@Test func drawAroundWhatStandsAtTheEdgeOfTheScreen() {
    let tall = CGRect(x: 0, y: 0, width: 1440, height: 2560)
    // The three that were asked for: the last, made bigger to be sure, leaves the screen itself.
    for picture in [CGRect(x: 1382, y: 636, width: 48, height: 48), CGRect(x: 1378, y: 632, width: 56, height: 56),
                    CGRect(x: 1366, y: 620, width: 80, height: 80)] {
        for shape in [Mark.Shape.circle, .box, .arrow] {
            let placed = Drawing.placed([Mark(shape: shape, target: picture, label: "1 Click here")], screens: [tall], keepOut: panel)
            #expect(placed.first.map { tall.contains($0.outline) } == true, "\(shape) \(picture)")
            // All but a sliver at the edge is inside it.
            #expect(placed.first.map { $0.outline.contains(picture.intersection(tall.insetBy(dx: 8, dy: 8))) } == true)
            #expect(placed.first?.labelFrame.map { tall.contains($0) } == true)
        }
    }
    // Right in the corner too, but not half off the screen, and never into the panel.
    let corner = Mark(shape: .circle, target: CGRect(x: 1410, y: 2530, width: 30, height: 30))
    #expect(Drawing.placed([corner], screens: [tall], keepOut: panel).count == 1)
    for x in [0.0, 1, 1439] {
        let speck = Mark(shape: .box, target: CGRect(x: x, y: 636, width: 1, height: 1))
        #expect(Drawing.placed([speck], screens: [tall], keepOut: panel).isEmpty)
    }
    let off = Mark(shape: .circle, target: CGRect(x: 1420, y: 636, width: 48, height: 48))
    #expect(Drawing.placed([off], screens: [tall], keepOut: panel).isEmpty)
    #expect(Drawing.placed([corner], screens: [tall], keepOut: corner.target.offsetBy(dx: -40, dy: 0)).isEmpty)
}

/// The answer points to the drawing ("where I put the circle"), so it is still there to be seen.
@Test func drawStaysWithTheAnswer() {
    #expect(Drawing.stays(after: .working(.agent), failed: false, answer: "Click where I put the circle."))
    #expect(!Drawing.stays(after: .stopping(.agent), failed: false, answer: "Click there."))
    #expect(!Drawing.stays(after: .working(.agent), failed: true, answer: "It broke."))
    #expect(!Drawing.stays(after: .working(.agent), failed: false, answer: ""))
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

/// Eric's box around a menu item had four loose strokes that crossed at the corners.
@Test func drawBoxesAreNeat() {
    let rect = CGRect(x: 304.4, y: 752, width: 214, height: 34)
    let path = Drawing.box(rect)
    var starts = 0, closes = 0, corners = 0
    path.applyWithBlock { element in
        switch element.pointee.type {
        case .moveToPoint: starts += 1
        case .closeSubpath: closes += 1
        case .addCurveToPoint, .addQuadCurveToPoint: corners += 1
        default: break
        }
    }
    // One closed line that nowhere leaves the rectangle.
    #expect(starts == 1 && closes == 1 && corners >= 4)
    #expect(path.boundingBoxOfPath == CGRect(x: 304, y: 752, width: 214, height: 34))
    #expect(!Drawing.box(CGRect(x: 0, y: 0, width: 12, height: 12)).isEmpty)
    // Room around words; around a whole row of a menu hardly any, or it covers the words of the next one.
    for (height, room) in [(16.0, 5.0), (24, 1), (60, 1)] {
        let row = CGRect(x: 310, y: 758, width: 204, height: height)
        let outline = Drawing.placed([Mark(shape: .box, target: row)], screens: [screen], keepOut: panel).first?.outline
        #expect(outline == row.insetBy(dx: -room, dy: -room))
    }
}

/// The menu closed, and the box around its item stayed behind over a note.
@Test func drawGoesWhenTheUserClicks() {
    let marks = [200.0, 300].map { Mark(shape: .box, target: CGRect(x: $0, y: 400, width: 40, height: 20)) }
    let placed = Drawing.placed(marks, screens: [screen], keepOut: panel)
    let away = CGPoint(x: 900, y: 700)
    #expect(Drawing.gone([placed[0]], clicked: away) == [true])
    // Several steps: the one that was done goes.
    #expect(Drawing.gone(placed, clicked: away) == [false, false])
    #expect(Drawing.gone(placed, clicked: CGPoint(x: 220, y: 410)) == [true, false])
    #expect(Drawing.gone([], clicked: away).isEmpty)
}
