"""Unit checks for lib/wrangle/linux/voice_hud.py without GTK; run by voice_hud_test.rb."""
import importlib.util
import pathlib
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
PATH = pathlib.Path(__file__).parent.parent / "lib/wrangle/linux/voice_hud.py"
SPEC = importlib.util.spec_from_file_location("voice_hud", PATH)
hud = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(hud)


class MessageTest(unittest.TestCase):
    def test_show_and_hide(self):
        line = '{"show": {"style": "ask", "title": "Click Delete", "detail": "In Ghostty", "hint": "Tap"}}'
        self.assertEqual(hud.parse(line), ("show", "ask", "Click Delete", "In Ghostty", "Tap"))
        self.assertEqual(hud.parse('{"hide": 3}'), ("hide", 3))

    def test_the_style_is_never_taken_from_the_words(self):
        self.assertEqual(hud.parse('{"show": {"style": "fancy", "title": "x"}}')[1], "failure")
        self.assertIsNone(hud.parse("not json"))
        self.assertIsNone(hud.parse("[1]"))
        self.assertIsNone(hud.parse('{"other": 1}'))

    def test_a_long_text_is_cut(self):
        self.assertEqual(hud.brief("a\nb\nc", lines=2), "a\nb …")
        self.assertEqual(hud.brief("x" * 600), "x" * 500 + " …")
        self.assertEqual(hud.brief("short"), "short")


class WidthTest(unittest.TestCase):
    def test_the_longest_line_up_to_the_panel(self):
        self.assertEqual(hud.width("ab\nabcd"), 4)
        self.assertEqual(hud.width("x" * 90), 52)
        self.assertEqual(hud.width(""), 0)


class LevelTest(unittest.TestCase):
    def test_silence_to_a_loud_voice(self):
        self.assertEqual(hud.level(-120.0), 0.0)
        self.assertEqual(hud.level(float("-inf")), 0.0)
        self.assertEqual(hud.level(0.0), 1.0)
        self.assertAlmostEqual(hud.level(-37.5), 0.5)
        self.assertEqual(hud.RECORD.size, 16)


class ThemeTest(unittest.TestCase):
    def test_the_current_omarchy_theme_wins(self):
        with tempfile.TemporaryDirectory() as home:
            theme = pathlib.Path(home) / ".local/state/omarchy/current/theme"
            theme.mkdir(parents=True)
            (theme / "colors.toml").write_text('mode = "dark"\nbackground = "#000000"\nred = "#ff0000"\n# x = "#1"\n')
            colors = hud.theme_colors(home)
            self.assertEqual(colors["background"], "#000000")
            self.assertEqual(colors["failure"], "#ff0000")
            self.assertEqual(colors["done"], hud.FALLBACK["done"])
            self.assertIn(".badge.failure { background: #ff0000; }", hud.css(colors))

    def test_by_name_or_not_at_all(self):
        with tempfile.TemporaryDirectory() as home:
            self.assertEqual(hud.theme_colors(home), hud.FALLBACK)
            state = pathlib.Path(home) / ".local/state/omarchy/current"
            state.mkdir(parents=True)
            (state / "theme.name").write_text("mine\n")
            mine = pathlib.Path(home) / ".config/omarchy/themes/mine"
            mine.mkdir(parents=True)
            (mine / "colors.toml").write_text('accent = "#123456"\n')
            self.assertEqual(hud.theme_colors(home)["accent"], "#123456")


if __name__ == "__main__":
    unittest.main()
