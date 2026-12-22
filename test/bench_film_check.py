"""Unit checks for bench/osworld/film.py's reading of a run; run by bench_quick_test.rb. Needs no Pillow."""
import importlib.util
import io
import pathlib
import sys
import tempfile
import types
import unittest

sys.dont_write_bytecode = True
PATH = pathlib.Path(__file__).parent.parent / "bench/osworld/film.py"
SPEC = importlib.util.spec_from_file_location("film", PATH)
film = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(film)


class FilmTest(unittest.TestCase):
    def test_labels_come_from_both_tools_replies(self):
        reply = ('  31  "Data"  at 377,45 34x14\n 368  check menu item  "Format > Text > Strikethrough"  (press)\n'
                 "   9  combo box  (press)\n  10  button  (Close Document)  (press)\n  new: 1152 radio button 'Descending'\n  7  [icon]  at 1,2 3x4")
        self.assertEqual({31: "Data", 368: "Format > Text > Strikethrough", 9: "combo box", 10: "Close Document", 1152: "Descending"},
                         film.labels_in(reply))

    def test_actions_read_as_a_person_would_say_them(self):
        say = film.sentence
        self.assertEqual('Click "Data"', say("vnc", {"action": "click", "ref": 31}, {31: "Data"}))
        batch = {"action": "steps", "steps": [{"action": "click", "says": "File"}, {"action": "key", "key": "ctrl+s"}]}
        self.assertEqual('Click "File"  ›  Press Ctrl + S', say("vnc", batch, {}))
        self.assertEqual('Press "OK"', say("atspi", {"action": "steps", "steps": [{"action": "press", "name": "OK"}]}, {}))
        self.assertEqual("Double-click at 5, 6", say("vnc", {"action": "click", "x": 5, "y": 6, "count": 2}, {}))
        self.assertEqual("Ctrl + Shift + End", film.pretty_key("ctrl+shift+End"))
        self.assertEqual("Press Ctrl + A", say("vnc", dict(action="key", key="ctrl+a"), {}))
        self.assertEqual('Type "D1 ⏎"', say("vnc", {"action": "type", "text": "D1\\n"}, {}))
        self.assertEqual("Press #4", say("atspi", {"action": "press", "ref": 4}, {}))

    def test_a_scene_counts_from_its_own_start_and_needs_a_result(self):
        events = [{"t": 0, "kind": "run"}, {"t": 10, "kind": "task", "id": "a", "title": "A"},
                  {"t": 11, "kind": "tool", "tool": "atspi", "args": {"action": "press", "ref": 1}},
                  {"t": 13, "kind": "reply", "text": "confirmed: the app changed", "point": [1, 2]},
                  {"t": 20, "kind": "played"}, {"t": 21, "kind": "result", "passed": True, "seconds": 10, "check": ""},
                  {"t": 30, "kind": "task", "id": "b", "title": "cut short"}]
        only, = film.scenes(events)
        self.assertEqual((10, 1, 2, "confirmed: the app changed"),
                         (only["end"], only["actions"][0]["at"], only["actions"][0]["took"], only["actions"][0]["note"]))

    def test_a_long_run_is_sped_up_only_as_much_as_needed(self):
        self.assertEqual(1.0, film.speed_for([{"end": 50}] * 6, 600))
        self.assertEqual(1.2, film.speed_for([{"end": 60}] * 12, 12 * 4.2 + 600))
        speed = film.speed_for([{"end": 71}] * 12, 600)
        self.assertLessEqual(sum(film.length({"end": 71}, speed) for _ in range(12)), 600)

    def test_the_stream_splits_into_frames(self):
        stream = b"\xff\xd8one\xff\xd9\xff\xd8two\xff\xd9\xff\xd8cut"
        with tempfile.TemporaryDirectory() as folder:
            stdin, sys.stdin = sys.stdin, types.SimpleNamespace(buffer=io.BufferedReader(io.BytesIO(stream)))
            try:
                film.record(folder)
            finally:
                sys.stdin = stdin
            rows = [line.split()[1:] for line in (pathlib.Path(folder) / "frames.idx").read_text().splitlines()]
        self.assertEqual([["0", "7"], ["7", "7"]], rows)


if __name__ == "__main__":
    unittest.main(verbosity=0)
