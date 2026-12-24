"""Unit checks for lib/wrangle/linux/ocr_helper.py with rapidocr faked; run by ocr_helper_test.rb."""
import importlib.util
import pathlib
import sys
import types
import unittest

sys.dont_write_bytecode = True
PATH = pathlib.Path(__file__).parent.parent / "lib/wrangle/linux/ocr_helper.py"
SPEC = importlib.util.spec_from_file_location("ocr_helper", PATH)
helper = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(helper)


class EngineTest(unittest.TestCase):
    def test_a_faint_box_of_text_is_kept(self):
        made = []
        fake = types.ModuleType("rapidocr")
        fake.RapidOCR = lambda params: made.append(params) or "engine"
        sys.modules["rapidocr"] = fake
        helper.engines[:] = []
        self.assertEqual(helper.engine(), "engine")
        # A lone low-contrast GTK button scored about 0.4 and read empty at rapidocr's default 0.5.
        self.assertLess(made[0]["Det.box_thresh"], 0.4)


if __name__ == "__main__":
    unittest.main()
