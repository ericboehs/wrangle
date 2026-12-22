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


class FieldTest(unittest.TestCase):
    def test_a_box_that_shows_the_same_amount_in_its_own_unit_took_it(self):
        for wanted, shown in (('1.00"', "1.00\u2033"), ("20 mm", "0.79\u2033"), ("20 cm", "7.87\u2033"), ("2", "2"),
                              ("5", "5 pt"), ("1,5 cm", "1.50 cm"), ("50%", "50%")):
            self.assertTrue(helper.same_amount(wanted, shown), (wanted, shown))

    def test_a_limit_or_another_value_is_not_the_same_amount(self):
        for wanted, shown in (("500", "100"), ("20 mm", "0.20\u2033"), ("5 pt", "5 cm"), ("5 px", "5 cm"), ("abc", "0"),
                              ("20 mm", None), ("2", "")):
            self.assertFalse(helper.same_amount(wanted, shown), (wanted, shown))

    def test_a_colour_may_come_back_in_capitals_but_other_text_may_not(self):
        self.assertTrue(helper.same_colour("#ff0000", "#FF0000"))
        self.assertTrue(helper.same_colour("ff0000", "#FF0000"))
        for wanted, shown in (("#ff0000", "#FF0001"), ("quiet", "QUIET"), ("#ff0000", None)):
            self.assertFalse(helper.same_colour(wanted, shown), (wanted, shown))

    def test_only_number_boxes_and_dialog_fields_are_left(self):
        rows = [record("/f", role="frame"), record("/n", role="text", parent="/f"), record("/s", role="spin button", parent="/f"),
                record("/d", role="dialog"), record("/p", role="panel", parent="/d"), record("/h", role="text", parent="/p"),
                record("/para", role="paragraph", parent="/d")]
        by_path = {row["path"]: row for row in rows}
        self.assertEqual(["/s", "/h"], [r["path"] for r in rows if helper.applies_on_leaving(r, by_path)])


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


class NamedStepTest(unittest.TestCase):
    def test_names_ignore_case_spaces_and_a_trailing_ellipsis(self):
        self.assertEqual("sort key", helper.normalize_name("  Sort   Key\u2026 "))
        self.assertEqual("data > sort ascending", helper.normalize_name("Data >  Sort Ascending..."))
        self.assertEqual("sort", helper.normalize_name("SORT..."))
        self.assertEqual("sort", helper.normalize_name("Sort \u2026"))

    def test_a_closed_menu_path_matches_as_observe_lists_it(self):
        records = [
            record("/bar", "", "menu bar", None, ops=[]),
            record("/data", "Data", "menu", "/bar", ops=["press"]),
            record("/sort", "Sort", "menu", "/data", ops=["press"]),
            record("/item", "Ascending", "menu item", "/sort", ("showing",), ops=["press"]),
        ]
        self.assertEqual("/item", helper.choose_named(records, "Data > Sort > Ascending", "press")[0]["path"])
        self.assertEqual("/item", helper.choose_named(records, " data  > sort > ascending... ", "press")[0]["path"])

    def test_a_name_must_equal_whole_words_and_take_the_action(self):
        button = record("/b", "Save changes", "button", ops=["press"])
        field = record("/f", "Field", "entry", ops=["set-text"])
        hidden = record("/h", "Hidden", "button", ops=[], states=["hidden"])
        disabled = record("/d", "Disabled", "button", ops=[], states=["disabled"])
        records = [button, field, hidden, disabled]
        self.assertEqual([], helper.choose_named(records, "Save", "press")[2])
        self.assertEqual("/b", helper.choose_named(records, "save changes", "press")[0]["path"])
        self.assertEqual([], helper.choose_named(records, "Save changes", "set_text")[2])
        self.assertEqual("/f", helper.choose_named(records, "Field", "set_text")[0]["path"])
        self.assertEqual([], helper.choose_named(records, "Hidden", "press")[2])
        self.assertEqual([], helper.choose_named(records, "Disabled", "press")[2])

    def test_one_new_match_wins_over_recreated_sheet_cells(self):
        def cell(path, place):
            return record(path, "Amount", "table cell", "/sheet", ops=["press"], place=place, box=[1, place[1], 9, 9])

        earlier = [record("/sheet", "Sheet", "table", "/doc", ops=[]), cell("/old1", [0, 1]), cell("/old2", [0, 2])]
        popup = record("/popup", "Amount", "table cell", "/popup", ops=["press"], place=[0, 0], box=[2, 2, 9, 9])
        current = [record("/sheet", "Sheet", "table", "/doc", ops=[]), cell("/new1", [0, 1]),
                   cell("/new2", [0, 2]), popup]
        chosen, new, matches = helper.choose_named(current, "Amount", "press", earlier)
        self.assertEqual("/popup", chosen["path"])
        self.assertTrue(new)
        self.assertEqual(1, len(matches))

    def test_several_matches_without_exactly_one_new_are_never_guessed(self):
        same = [record("/a", "Twin", "button", ops=["press"]), record("/b", "Twin", "button", ops=["press"])]
        chosen, new, matches = helper.choose_named(same, "Twin", "press", same)
        self.assertIsNone(chosen)
        self.assertFalse(new)
        self.assertEqual(2, len(matches))
        earlier = [record("/a", "Twin", "button", ops=["press"])]
        self.assertEqual("/b", helper.choose_named(same, "Twin", "press", earlier)[0]["path"])
        two_new = [record("/c", "Twin", "button", ops=["press"]), record("/d", "Twin", "button", ops=["press"])]
        self.assertIsNone(helper.choose_named(two_new, "Twin", "press", [])[0])
        self.assertEqual([], helper.choose_named(same, "Missing", "press", earlier)[2])

    def test_an_item_of_a_menu_that_just_opened_is_new(self):
        button = record("/b", "Copy", "button", ops=["press"])
        shut = record("/m", "Copy", "menu item", "/menu", ops=["press"], showing=False)
        shown = dict(shut, showing=True)
        self.assertEqual("/m", helper.choose_named([button, shown], "Copy", "press", [button, shut])[0]["path"])
        self.assertIsNone(helper.choose_named([button, shut], "Copy", "press", [button])[0])

    def test_a_button_that_was_just_enabled_is_new(self):
        old = record("/a", "OK", "button", ops=["press"])
        off = record("/b", "OK", "button", ops=[], states=["disabled"])
        now = record("/b", "OK", "button", ops=["press"])
        self.assertEqual("/b", helper.choose_named([old, now], "OK", "press", [old, off])[0]["path"])

    def test_the_exact_name_wins_among_equals(self):
        sort = record("/a", "Sort", "button", ops=["press"])
        dialog = record("/b", "Sort...", "button", ops=["press"])
        self.assertEqual("/b", helper.choose_named([sort, dialog], "Sort...", "press")[0]["path"])
        self.assertEqual("/a", helper.choose_named([sort, dialog], "Sort", "press")[0]["path"])


class FindNamedTest(unittest.TestCase):
    old = record("/old", "OK", "button", ops=["press"])
    dialog = record("/new", "OK", "button", ops=["press"])
    menu_item = record("/item", "Save", "menu item", "/file", ops=["press"], showing=False)

    def setUp(self):
        self.saved = helper.fresh_read, helper.NAME_SECONDS, helper.STALE_SECONDS
        helper.NAME_SECONDS, helper.STALE_SECONDS = 0.1, 0.05

    def tearDown(self):
        helper.fresh_read, helper.NAME_SECONDS, helper.STALE_SECONDS = self.saved

    def find(self, reads, name="OK", settling=True, closed=(), earlier=None):
        self.reads, queue = 0, list(reads)

        def fresh_read(_row, everything=False):
            records = queue[0] + list(closed) if everything else (queue.pop(0) if len(queue) > 1 else queue[0])
            self.reads += not everything
            read = Read(records)
            read.objects = {r["path"]: r["path"] for r in records}
            return read

        helper.fresh_read = fresh_read
        return helper.find_named({}, name, "press", earlier or [self.old], settling)[0]

    def test_a_slow_dialog_beats_the_same_name_behind_it(self):
        self.assertEqual("/new", self.find([[self.old], [self.old], [self.old, self.dialog]]))

    def test_an_old_match_is_taken_when_nothing_new_comes(self):
        self.assertEqual("/old", self.find([[self.old]]))
        self.assertGreater(self.reads, 1)

    def test_an_old_match_is_taken_at_once_when_nothing_can_be_opening(self):
        self.assertEqual("/old", self.find([[self.old]], settling=False))
        self.assertEqual(1, self.reads)

    def test_a_name_that_comes_late_is_found(self):
        self.assertEqual("/new", self.find([[], [], [self.dialog]], settling=False))

    def test_a_closed_menu_item_is_found_and_still_there_after_the_wait(self):
        self.assertEqual("/item", self.find([[self.old]], name="Save", closed=[self.menu_item]))

    def test_several_and_none_are_refused(self):
        twins = [self.old, record("/twin", "OK", "button", ops=["press"])]
        with self.assertRaisesRegex(helper.Refused, "matches 2 elements"):
            self.find([twins], earlier=twins)
        with self.assertRaisesRegex(helper.Refused, "no element named 'Nope'"):
            self.find([[self.old]], name="Nope")


class PressActionTest(unittest.TestCase):
    def test_a_busy_answer_is_asked_again_and_the_name_is_fresh(self):
        names = ["check"]
        answers = [TypeError("busy"), 1]

        class FakeAction:
            @staticmethod
            def get_action_name(_node, index):
                return names[index]

        class FakeAtspi:
            Action = FakeAction

        class Node:
            path = "/box"
            app = type("App", (), {"bus_name": ":1.9"})()

            def get_action_iface(self):
                return True

            def get_n_actions(self):
                answer = answers.pop(0)
                if isinstance(answer, Exception):
                    raise answer
                return answer

        saved = (getattr(helper, "Atspi", None), getattr(helper, "GLib", None))
        helper.ACTIONS.clear()
        try:
            helper.Atspi = FakeAtspi
            helper.GLib = type("GLib", (), {"Error": OSError})
            self.assertIsNone(helper.press_action(Node()))
            self.assertEqual([0, "check"], helper.press_action(Node()))
            names[0] = "uncheck"
            self.assertEqual([0, "uncheck"], helper.press_action(Node()))
            helper.ACTIONS.clear()
            answers[:] = [0]
            self.assertIsNone(helper.press_action(Node()))
            self.assertIsNone(helper.press_action(Node()), "an answered none is not asked again")
        finally:
            helper.Atspi, helper.GLib = saved
            helper.ACTIONS.clear()


if __name__ == "__main__":
    unittest.main(verbosity=0)
