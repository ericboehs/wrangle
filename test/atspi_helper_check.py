"""Unit checks for lib/wrangle/linux/atspi_helper.py with its reads faked; run by atspi_test.rb."""
import importlib.util
import pathlib
import sys
import unittest

sys.dont_write_bytecode = True
PATH = pathlib.Path(__file__).parent.parent / "lib/wrangle/linux/atspi_helper.py"
SPEC = importlib.util.spec_from_file_location("atspi_helper", PATH)
helper = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(helper)
helper.time.sleep = lambda _seconds: None
helper.CONFIRM_SECONDS = 0.05


def record(path, name="", role="label", parent=None, states=(), **extra):
    made = {"path": path, "parent": parent, "name": name, "role": role, "states": list(states), **extra}
    return dict(made, look=helper.name_digest(repr(helper.fingerprint(made))))


class Read:
    def __init__(self, records):
        self.records = records
        self.objects = {}


def judge(target, before, reads, restless=(), windows=((), ())):
    """What Watch says when the app then reads as each of `reads` in turn, the last one for good."""
    queue = list(reads)
    helper.fresh_read = lambda _row: Read(queue.pop(0) if len(queue) > 1 else queue[0])
    helper.windows = lambda: list(windows[1])
    watch = helper.Watch({}, target, before, list(windows[0]), restless)
    return watch.judge() + (watch.changes,)


class WatchTest(unittest.TestCase):
    button = record("/b", "Go", "button")

    def test_a_change_confirms(self):
        before = [self.button, record("/c", "count 0")]
        verdict, detail, changes = judge(self.button, before, [before, [self.button, record("/c", "count 1")]])
        self.assertEqual(("confirmed", "the app changed"), (verdict, detail))
        self.assertEqual("'count 0'", changes[0]["from"])

    def test_nothing_changing_does_not(self):
        verdict, detail, _ = judge(self.button, [self.button], [[self.button]])
        self.assertEqual("unconfirmed", verdict)
        self.assertIn("nothing in it changed", detail)

    def test_a_clock_known_before_the_press_is_no_proof(self):
        before = [self.button, record("/t", "tick 1")]
        verdict, detail, changes = judge(self.button, before, [[self.button, record("/t", "tick 2")]], restless={"/t"})
        self.assertEqual("unconfirmed", verdict)
        self.assertIn("by themselves", detail)
        self.assertTrue(changes[0]["restless"])

    def test_a_clock_whose_text_node_is_replaced_is_no_proof(self):
        before = [self.button, record("/t", "tick 1"), record("/1", "tick 1", "static", "/t")]
        after = [self.button, record("/t", "tick 2"), record("/2", "tick 2", "static", "/t")]
        self.assertEqual("unconfirmed", judge(self.button, before, [after], restless={"/t"})[0])

    def test_a_check_box_must_flip_itself(self):
        box = record("/x", "Option", "check box")
        other = [box, record("/c", "count 1")]
        self.assertEqual("unconfirmed", judge(box, [box, record("/c", "count 0")], [other])[0])
        flipped = [record("/x", "Option", "check box", states=["checked"])]
        self.assertEqual(("confirmed", "checked: no -> yes"), judge(box, [box], [[box], flipped])[:2])

    def test_a_toggle_may_call_itself_checked(self):
        bold = record("/x", "Bold", "toggle button")
        after = [record("/x", "Bold", "toggle button", states=["checked"])]
        self.assertEqual(("confirmed", "checked: no -> yes"), judge(bold, [bold], [after])[:2])
        self.assertEqual("checked: yes -> no", judge(after[0], after, [[bold]])[1])

    def test_another_menu_opening_is_not_confirmed(self):
        file, sheet = record("/f", "File", "menu", "/bar"), record("/s", "Sheet", "menu", "/bar")
        opened = [record("/f", "File", "menu", "/bar", ["selected"]), sheet, record("/n", "New", "menu item", "/f")]
        self.assertEqual(("unconfirmed", "the app opened the 'File' menu instead"), judge(sheet, [file, sheet], [opened])[:2])
        self.assertEqual("confirmed", judge(file, [file, sheet], [opened])[0])

    def test_a_new_window_confirms(self):
        window = {"address": "0x1", "class": "calc", "title": "Save"}
        self.assertEqual("confirmed", judge(self.button, [self.button], [[self.button]], windows=([], [window]))[0])

    def test_moving_focus_is_no_proof(self):
        focused = [record("/b", "Go", "button", states=["focused"])]
        self.assertEqual("unconfirmed", judge(self.button, [self.button], [focused])[0])


class ReadingTest(unittest.TestCase):
    def test_restless_uses_both_reads_and_the_last_look(self):
        first = [record("/a", "x"), record("/t", "tick 1"), record("/slow", "10:01")]
        second = [record("/a", "x"), record("/t", "tick 2"), record("/slow", "10:01")]
        looks = {"/a": first[0]["look"], "/slow": record("/slow", "10:00")["look"]}
        self.assertEqual({"/t", "/slow"}, helper.restless(first, second, looks))

    def test_clip_cuts_at_a_space(self):
        self.assertEqual("short", helper.clip("short", 10))
        self.assertEqual("api key…", helper.clip("api key sk-abcdefghijkl", 14))

    def cell(self, path, text, states=("selected",)):
        return record(path, "A1", "table cell", "/table", states, text=text, box=[45, 169, 75, 17])

    # Calc gives selected cells new paths on every read. Same content and place is the same cell.
    def test_recreated_cells_are_not_changes(self):
        before = [record("/table", "Sheet", "table", "/doc"), self.cell("/old", "Date")]
        after = [record("/table", "Sheet", "table", "/doc"), self.cell("/new", "Date")]
        self.assertEqual([], helper.tree_changes(before, after))

    def test_recreated_cells_are_not_restless(self):
        first = [self.cell("/old", "Date")]
        second = [self.cell("/new", "Date")]
        looks = {"/old": first[0]["look"]}
        self.assertEqual(set(), helper.restless(first, second, looks))

    def test_a_new_cell_value_still_confirms(self):
        before = [record("/table", "Sheet", "table", "/doc"), self.cell("/old", "Date")]
        after = [record("/table", "Sheet", "table", "/doc"), self.cell("/new", "Amount")]
        self.assertTrue(helper.tree_changes(before, after))

    def test_a_new_selection_still_confirms(self):
        before = [record("/table", "Sheet", "table", "/doc"), self.cell("/old", "Date", states=())]
        after = [record("/table", "Sheet", "table", "/doc"), self.cell("/new", "Date", states=("selected",))]
        self.assertTrue(helper.tree_changes(before, after))

    def test_a_sorted_column_still_confirms(self):
        before = [record("/table", "Sheet", "table", "/doc"),
                  record("/old1", "A1", "table cell", "/table", ("selected",), text="Date", box=[45, 169, 75, 17]),
                  record("/old2", "B1", "table cell", "/table", ("selected",), text="Amount", box=[120, 169, 56, 17])]
        after = [record("/table", "Sheet", "table", "/doc"),
                 record("/new1", "A1", "table cell", "/table", ("selected",), text="Amount", box=[45, 169, 75, 17]),
                 record("/new2", "B1", "table cell", "/table", ("selected",), text="Date", box=[120, 169, 56, 17])]
        changes = helper.tree_changes(before, after)
        self.assertEqual(4, len(changes))

    def test_a_recreated_cell_with_an_opened_dialog_reports_only_the_dialog(self):
        before = [record("/table", "Sheet", "table", "/doc"), self.cell("/old", "Date")]
        after = [record("/table", "Sheet", "table", "/doc"), self.cell("/new", "Date"),
                 record("/dialog", "Sort", "dialog", "/doc")]
        self.assertEqual([("new", "/dialog")],
                         [(c["kind"], c["path"]) for c in helper.tree_changes(before, after)])


class ComboTest(unittest.TestCase):
    def test_libreoffice_items_edit_then_activate(self):
        self.assertEqual(["edit", "activate"],
                         helper.combo_steps(["expand or contract", "edit", "activate"], "expand or contract"))
        self.assertEqual(["click"], helper.combo_steps(["click"], "click"))
        self.assertEqual(["press"], helper.combo_steps(["Press"], "press"))

    def test_a_combo_reads_back_by_name_text_or_selected_item(self):
        combo = record("/c", "Beta", "combo box")
        self.assertIn("Beta", helper.combo_value_reading([combo], "/c", "Beta", "/item"))
        qt = [record("/c", "Choice", "combo box"),
              record("/t", "", "text", "/c", text="Beta")]
        self.assertIn("Beta", helper.combo_value_reading(qt, "/c", "Beta", "/item"))
        chromium = [record("/c", "Choice", "combo box"),
                    record("/m", "", "menu", "/c"),
                    record("/i", "Beta", "menu item", "/m", ("selected",))]
        self.assertIn("Beta", helper.combo_value_reading(chromium, "/c", "Beta", "/i"))
        self.assertFalse(helper.combo_value_reading(chromium[:2], "/c", "Beta", "/i"))
        options = [record("/c", "Choice", "combo box"), record("/m", "", "menu", "/c"),
                   record("/i", "Beta", "menu item", "/m")]
        self.assertFalse(helper.combo_value_reading(options, "/c", "Beta", "/missing"))

    def test_a_highlighted_item_in_an_open_popup_is_not_yet_chosen(self):
        item = record("/i", "Beta", "table cell", "/popup", ["selected"])
        still_open = record("/c", "", "combo box", states=["checked"])
        self.assertFalse(helper.combo_value_reading([still_open, item], "/c", "Beta", "/i"))

    def test_only_the_reopened_popup_can_show_the_choice(self):
        sheet = record("/s1", "Amount", "table cell", "/sheet", ["selected"])
        recreated = record("/s2", "Amount", "table cell", "/sheet", ["selected"])
        popup = [record("/p1", "Date", "table cell", "/popup", ["selected"]),
                 record("/p2", "Amount", "table cell", "/popup")]
        self.assertFalse(helper.selected_in_popup([sheet], [recreated, *popup], "Amount"))
        self.assertTrue(helper.selected_in_popup([sheet], [recreated, *popup], "Date"))

    def test_a_menu_item_is_never_taken_for_a_combo_boxs(self):
        class Node:
            def __init__(self, role, parent=None):
                self.role, self.parent = role, parent

            def get_role_name(self):
                return self.role

            def get_parent(self):
                return self.parent

        self.assertFalse(helper.in_a_popup(Node("menu item", Node("menu", Node("menu bar")))))
        self.assertFalse(helper.in_a_popup(Node("table cell", Node("table", Node("document spreadsheet")))))
        self.assertTrue(helper.in_a_popup(Node("table cell", Node("table", Node("window")))))

    def test_an_open_combo_is_found_by_its_state(self):
        self.assertEqual("/c1", helper.open_combo_path([record("/c1", "A", "combo box", states=["expanded"]),
                                                       record("/c2", "B", "combo box")]))
        self.assertEqual("/c2", helper.open_combo_path([record("/c1", "A", "combo box"),
                                                       record("/c2", "B", "combo box", states=["focused"])]))
        self.assertIsNone(helper.open_combo_path([record("/c1", "A", "combo box")]))

    def test_pressing_a_combo_item_edits_then_activates_and_judges_the_combo(self):
        class FakeAction:
            calls = []
            names = ["expand or contract", "edit", "activate"]

            @staticmethod
            def get_action_name(_node, index):
                return FakeAction.names[index]

            @staticmethod
            def do_action(_node, index):
                FakeAction.calls.append(FakeAction.names[index])
                return True

        class FakeAtspi:
            Action = FakeAction

        class Node:
            path = "/item"

            def get_action_iface(self):
                return True

            def get_n_actions(self):
                return 3

        saved = (getattr(helper, "Atspi", None), helper.fresh_read, helper.snapshot, helper.windows,
                 helper.reopen_combo_check)
        combo = record("/combo", "", "combo box", "/dialog", ("checked",), ops=["press"], action=[0, "click"])
        item = record("/item", "Amount", "table cell", "/popup", ("selected",), action=[0, "expand or contract"])
        try:
            helper.Atspi = FakeAtspi
            helper.fresh_read = lambda _row, everything=False: Read([combo, item])
            helper.snapshot = lambda _row, reader: {"nodes": reader.records}
            helper.windows = lambda: []
            helper.reopen_combo_check = lambda _row, _path, name: "the combo box has %r selected" % name
            reply = helper.press_combo_item({}, Node(), item, "/combo", [], [])
        finally:
            helper.Atspi, helper.fresh_read, helper.snapshot, helper.windows, helper.reopen_combo_check = saved
        self.assertEqual(["edit", "activate"], FakeAction.calls)
        self.assertEqual("confirmed", reply["verdict"])
        self.assertIn("Amount", reply["detail"])

    def test_a_combo_that_does_not_read_back_is_unconfirmed(self):
        class FakeAction:
            calls = []

            @staticmethod
            def get_action_name(_node, index):
                return "select"

            @staticmethod
            def do_action(_node, index):
                FakeAction.calls.append(index)
                return True

        class FakeAtspi:
            Action = FakeAction

        class Node:
            path = "/item"

            def get_action_iface(self):
                return True

            def get_n_actions(self):
                return 1

        saved = (getattr(helper, "Atspi", None), helper.fresh_read, helper.snapshot, helper.windows,
                 helper.reopen_combo_check)
        combo = record("/combo", "Choice", "combo box", "/dialog", ops=["press"], action=[0, "open"])
        item = record("/item", "Beta", "menu item", "/menu", action=[0, "select"])
        try:
            helper.Atspi = FakeAtspi
            helper.fresh_read = lambda _row, everything=False: Read([combo, item])
            helper.snapshot = lambda _row, reader: {"nodes": reader.records}
            helper.windows = lambda: []
            helper.reopen_combo_check = lambda _row, _path, _name: False
            reply = helper.press_combo_item({}, Node(), item, "/combo", [], [])
        finally:
            helper.Atspi, helper.fresh_read, helper.snapshot, helper.windows, helper.reopen_combo_check = saved
        self.assertEqual("unconfirmed", reply["verdict"])
        self.assertIn("does not read back as 'Beta'", reply["detail"])


if __name__ == "__main__":
    unittest.main(verbosity=0)
