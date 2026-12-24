
// Appended to the helper by test/long_list_test.rb, in place of its own ending.
var made: pid_t = 100_000
func make(_ role: String, _ answer: [String: Any] = [:], _ children: [AXUIElement] = []) -> AXUIElement {
    made += 1
    let element = AXUIElementCreateApplication(made)
    answers[MadeUp(element: element)] = answer.merging(["AXRole": role, "AXChildren": children]) { $1 }
    for child in children { answers[MadeUp(element: child)]!["AXParent"] = element }
    return element
}
func set(_ element: AXUIElement, _ name: String, _ value: Any) { answers[MadeUp(element: element)]![name] = value }
func check(_ name: String, _ holds: Bool) { print(holds ? "ok " + name : "FAILED " + name) }

// 60 rows with a title of their own and nothing inside, the first 6 on screen.
let rows = (0..<60).map { make("AXRow", ["AXTitle": "Item \($0)"], [make("AXCell")]) }
let table = make("AXTable", ["AXRows": rows, "AXVisibleRows": Array(rows[0..<6])], rows)
let window = make("AXWindow", [:], [table])
func list() -> Listing { listedChildren(table, role: "table", closer: false) }
func hidden() -> Bool { selectionOffScreen(table, listed: list().listed.map { $0.1 }) }

check("rows off screen are counted", list().offScreen == 54 && list().listed.count == 6)
check("a list that cannot say what is selected may hide it", hidden())
set(table, "AXSelectedRows", [AXUIElement]())
check("nothing is selected", !hidden())
set(table, "AXSelectedRows", [rows[2]])
check("a listed row is selected", !hidden())
set(table, "AXSelectedRows", [rows[2], rows[40]])
check("one of two selected rows is not listed", hidden())
set(table, "AXSelectedRows", [rows[2]])
set(table, "AXSelectedCells", [(answers[MadeUp(element: rows[3])]!["AXChildren"] as! [AXUIElement])[0]])
check("a selected cell of a listed row", !hidden())
set(table, "AXSelectedCells", [(answers[MadeUp(element: rows[50])]!["AXChildren"] as! [AXUIElement])[0]])
check("a selected cell of a row not listed", hidden())
set(table, "AXSelectedCells", [AXUIElement]())
errors[MadeUp(element: table)] = ["AXSelectedChildren": .failure]
check("a selection that cannot be read", hidden())
errors[MadeUp(element: table)] = ["AXSelectedRows": .cannotComplete]
check("a selection that times out", hidden())
errors[MadeUp(element: table)] = ["AXSelectedRows": .noValue]
check("a list that says it has no selection", !hidden())
errors = [:]

let buttons = (0..<60).map { make("AXButton", ["AXTitle": "Button \($0)"]) }
let group = make("AXGroup", ["AXVisibleChildren": Array(buttons[0..<10])], buttons)
let grouped = listedChildren(group, role: "group", closer: false)
check("a group of buttons is read whole", grouped.offScreen == 0 && grouped.listed.count == 60)
let buttonList = make("AXList", ["AXVisibleChildren": Array(buttons[0..<10])], buttons)
check("so is a list of buttons", listedChildren(buttonList, role: "list", closer: false).listed.count == 60)
let many = make("AXGroup", ["AXVisibleChildren": Array(buttons[0..<10])],
                (0..<130).map { make("AXButton", ["AXTitle": "Button \($0)"]) })
let cut = listedChildren(many, role: "group", closer: false)
check("what a longer one leaves out are not rows", cut.offScreen == 0 && cut.listed.count == 120 && cut.total == 130)

func refusal(_ index: Int, id: String) -> String? {
    let target: [String: Any] = ["path": [0, index],
                                 "rows": [["path": [0, index], "id": id, "total": 60] as [String: Any]]]
    do { try validateRows(rows[index], window: window, target: target) } catch HelperFailure.refused(_, let why, _, _) {
        return why
    } catch { return "?" }
    return nil
}
check("a row is told by its own title", rowKey(rows[2]).text == "Item 2")
let name = rowName(rowKey(rows[2]))
check("and may be acted on", refusal(2, id: name) == nil)
for error in [AXError.cannotComplete, .invalidUIElement] {
    errors[MadeUp(element: rows[3])] = ["AXTitle": error]
    check("not next to one that does not answer (\(error.rawValue))", refusal(2, id: name) != nil)
}
errors[MadeUp(element: rows[3])] = nil
errors[MadeUp(element: rows[2])] = ["AXDescription": .cannotComplete, "AXTitle": .noValue]
check("nor when it does not answer itself", refusal(2, id: name) != nil)
errors = [:]
set(rows[3], "AXTitle", "Item 2")
check("nor next to its twin", refusal(2, id: name) != nil)

let button = make("AXButton", ["AXTitle": "Archive", "actions": ["AXPress"]])
check("a control says what it does", operationMap(button, role: "button", subrole: nil)["PRESS"] != nil &&
    !operationReadFailed)
errors[MadeUp(element: button)] = ["actions": .failure]
check("one that will not say so is remembered", operationMap(button, role: "button", subrole: nil).isEmpty &&
    operationReadFailed)
errors[MadeUp(element: button)] = ["actions": .actionUnsupported]
_ = operationMap(button, role: "button", subrole: nil)
check("but not for the next one", !operationReadFailed)
