"""Reads the text in pictures for `wrangle here click-text` and `wrangle do "click NAME"` on Linux.

Optional: it needs RapidOCR and onnxruntime, in the python named by $WRANGLE_OCR or in
~/.wrangle/ocr/venv/bin/python. Wrangle installs nothing; set it up with

    python3 -m venv ~/.wrangle/ocr/venv
    ~/.wrangle/ocr/venv/bin/pip install rapidocr onnxruntime

It stays up while one command runs, so a second picture costs no model load. Each line of stdin is
a JSON request {"path": picture}; the text is looked for at the picture's own size, shrunk to 1920 pixels
on its longer side when it is longer. A box of found text is kept when the reader is at least 0.3 sure of it,
not its default 0.5: a small low-contrast label alone on a plain window scores about 0.4 and was dropped,
so the picture read empty. Before the first request it prints {"ready": true} once rapidocr and
its models are loaded (the first run may download them). Each reply is one line of JSON:
{"lines": [[text, x, y, w, h, words], ...]} in the picture's pixels, where words is [[word, x, y, w, h], ...]
from the reader's own word boxes, or null; or {"error": message}.
"""
import json
import sys

engines = []
# How sure the reader must be of a box of text to keep it (rapidocr's default is 0.5).
BOX_THRESH = 0.3


def engine():
    if not engines:
        from rapidocr import RapidOCR

        engines.append(RapidOCR(params={
            "Global.max_side_len": 1920,
            "Det.limit_side_len": 1920,
            "Det.limit_type": "max",
            "Det.box_thresh": BOX_THRESH,
            "EngineConfig.onnxruntime.intra_op_num_threads": 4,
            "Global.use_cls": False,
        }))
    return engines[0]


def rect(box):
    xs = [float(point[0]) for point in box]
    ys = [float(point[1]) for point in box]
    left, top = int(min(xs)), int(min(ys))
    return [left, top, int(max(xs)) - left, int(max(ys)) - top]


def words_of(result, count):
    """The words' own boxes of each line, or None for a line without them."""
    found = getattr(result, "word_results", None) or ()
    if len(found) != count:
        return [None] * count
    lines = []
    for line in found:
        try:
            lines.append([[word, *rect(box)] for word, _score, box in line])
        except (TypeError, ValueError, IndexError):
            lines.append(None)
    return lines


def read(path):
    run = engine()
    try:
        result = run(path, return_word_box=True)
    except TypeError:  # a rapidocr without word boxes
        result = run(path)
    boxes = result.boxes if result.boxes is not None else []
    texts = list(result.txts or ())
    words = words_of(result, len(texts))
    lines = [[text, *rect(box), words[index]] for index, (box, text) in enumerate(zip(boxes, texts))]
    lines.sort(key=lambda line: (line[2], line[1]))
    return lines


def main():
    try:
        import rapidocr  # noqa: F401
    except ImportError as error:
        print(json.dumps({"error": "rapidocr is not installed in %s: %s" % (sys.executable, error)}), flush=True)
        return
    try:
        engine()
    except Exception as error:  # noqa: BLE001 - say why, rather than a traceback nobody reads
        print(json.dumps({"error": "the reader did not load: %s: %s" % (type(error).__name__, error)}), flush=True)
        return
    print(json.dumps({"ready": True}), flush=True)
    for request in sys.stdin:
        try:
            asked = json.loads(request)
            reply = {"lines": read(asked["path"])}
        except Exception as error:  # one bad picture must not end the reader
            reply = {"error": "%s: %s" % (type(error).__name__, error)}
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    main()
