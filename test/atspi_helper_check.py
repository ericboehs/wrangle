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


def record(path, name="", role="label", parent=None, states=()):
    made = {"path": path, "parent": parent, "name": name, "role": role, "states": list(states)}
    return dict(made, look=helper.name_digest(repr(helper.fingerprint(made))))


class Read:
    def __init__(self, records):
        self.records = records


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


if __name__ == "__main__":
    unittest.main(verbosity=0)
