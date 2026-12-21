import Foundation
import XCTest

@testable import VNCCore

final class BriefRefsTests: XCTestCase {
    func box(_ ref: Int, _ text: String, _ x: Int, _ y: Int, _ w: Int = 100, _ h: Int = 20,
             kind: RefKind = .text) -> ObservedBox {
        ObservedBox(ref: ref, kind: kind, text: text, confidence: 0.9, x: x, y: y, w: w, h: h)
    }

    func testNoPreviousStateFallsBackToFullList() {
        let current = [box(1, "one", 0, 0), box(2, "two", 0, 40)]
        XCTAssertNil(BriefRefs.select(current: current, previous: nil, pointer: (0, 0), width: 1000))
    }

    func testUnchangedRefsAreHiddenAndChangedTextRefsAreListed() {
        let previous = [box(1, "Rule 1", 100, 100), box(2, "old text", 100, 200)]
        let current = [box(1, "Rule 1", 100, 100), box(2, "new text", 100, 200), box(3, "New line", 800, 800)]
        let selection = BriefRefs.select(current: current, previous: previous, pointer: nil, width: 1000)
        XCTAssertEqual(selection?.refs.map(\.ref), [2, 3])
        XCTAssertEqual(selection?.changed, 2)
        XCTAssertEqual(selection?.near, 0)
    }

    func testSameTextMovedFarAwayIsNewButNearbyMoveMatches() {
        let previous = [box(1, "Save", 100, 100)]
        let nearby = [box(1, "Save", 110, 105)]
        let selection = BriefRefs.select(current: nearby, previous: previous, pointer: nil, width: 1000)
        XCTAssertEqual(selection?.changed, 0)
        XCTAssertEqual(selection?.refs, [])

        let far = [box(1, "Save", 800, 800)]
        let moved = BriefRefs.select(current: far, previous: previous, pointer: nil, width: 1000)
        XCTAssertEqual(moved?.changed, 1)
        XCTAssertEqual(moved?.refs.map(\.ref), [1])
    }

    func testIconsCountAsChangedOnlyWhenNew() {
        let previous = [box(1, "icon", 100, 100, 30, 30, kind: .icon)]
        let same = [box(1, "icon", 104, 102, 30, 30, kind: .icon)]
        let selection = BriefRefs.select(current: same, previous: previous, pointer: nil, width: 1000)
        XCTAssertEqual(selection?.changed, 0)

        let added = same + [box(2, "icon", 600, 600, 30, 30, kind: .icon)]
        let addedSelection = BriefRefs.select(current: added, previous: previous, pointer: nil, width: 1000)
        XCTAssertEqual(addedSelection?.changed, 1)
        XCTAssertEqual(addedSelection?.refs.map(\.ref), [2])
    }

    func testNearRefsUseRadiusFromInputPointToBoxEdge() {
        // Width 1000, radius 120 px. Box 1 contains the point; box 2 is 100 px away; box 3 is far.
        let current = [
            box(1, "inside", 400, 400, 100, 20),
            box(2, "near", 550, 400, 100, 20),
            box(3, "far", 900, 900, 100, 20),
        ]
        let selection = BriefRefs.select(
            current: current, previous: current, pointer: (450, 410), width: 1000)
        XCTAssertEqual(selection?.refs.map(\.ref), [1, 2])
        XCTAssertEqual(selection?.changed, 0)
        XCTAssertEqual(selection?.near, 2)
    }

    func testCapKeepsChangedFirstThenNearestAndCountsMatchSelection() {
        // 3 changed refs far away plus 5 near unchanged refs, cap 5 => 3 changed + 2 nearest near.
        var previous: [ObservedBox] = []
        var current: [ObservedBox] = []
        for index in 0..<5 {
            let x = 400 + index * 40
            previous.append(box(index + 1, "near \(index)", x, 400))
            current.append(box(index + 1, "near \(index)", x, 400))
        }
        for index in 0..<3 {
            current.append(box(10 + index, "new \(index)", 900, 900 + index * 30))
        }
        let selection = BriefRefs.select(
            current: current, previous: previous, pointer: (420, 410), width: 1000, cap: 5)
        XCTAssertEqual(selection?.changed, 3)
        XCTAssertEqual(selection?.near, 2)
        XCTAssertEqual(selection?.refs.count, 5)
        let refs = Set(selection?.refs.map(\.ref) ?? [])
        XCTAssertTrue(refs.isSuperset(of: [10, 11, 12]))
        XCTAssertTrue(refs.contains(1))
        XCTAssertTrue(refs.contains(2))
    }

    func testNearRefThatAlsoChangedIsCountedOnceAsChanged() {
        let previous = [box(1, "old", 400, 400), box(2, "near", 450, 400)]
        let current = [box(1, "new", 400, 400), box(2, "near", 450, 400)]
        let selection = BriefRefs.select(
            current: current, previous: previous, pointer: (410, 410), width: 1000)
        XCTAssertEqual(selection?.changed, 1)
        XCTAssertEqual(selection?.near, 1)
        XCTAssertEqual(selection?.refs.count, 2)
    }
}
