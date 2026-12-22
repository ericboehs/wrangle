"""Reads the text in pictures for `wrangle here click-text` and `wrangle do "click NAME"` on Linux.

Optional: it needs RapidOCR and onnxruntime, in the python named by $WRANGLE_OCR or in
~/.wrangle/ocr/venv/bin/python. Wrangle installs nothing; set it up with

    python3 -m venv ~/.wrangle/ocr/venv
    ~/.wrangle/ocr/venv/bin/pip install rapidocr onnxruntime

It stays up while one command runs, so a second picture costs no model load. Each line of stdin is
a JSON request {"path": PNG, "side": N}, where the text finder shrinks the picture to N pixels on its
longer side (960 is fast; the full size finds smaller text). Each reply is one line of JSON:
{"lines": [[text, x, y, w, h], ...]} in the picture's pixels, or {"error": message}.
"""
import json
import sys

engines = {}


def engine(side):
    if side not in engines:
        from rapidocr import RapidOCR

        engines[side] = RapidOCR(params={
            "Global.max_side_len": max(1920, side),
            "Det.limit_side_len": side,
            "Det.limit_type": "max",
            "EngineConfig.onnxruntime.intra_op_num_threads": 4,
            "Global.use_cls": False,
        })
    return engines[side]


def read(path, side):
    result = engine(side)(path)
    lines = []
    boxes = result.boxes if result.boxes is not None else []
    for box, text in zip(boxes, result.txts or ()):
        xs = [float(point[0]) for point in box]
        ys = [float(point[1]) for point in box]
        left, top = int(min(xs)), int(min(ys))
        lines.append([text, left, top, int(max(xs)) - left, int(max(ys)) - top])
    lines.sort(key=lambda line: (line[2], line[1]))
    return lines


def main():
    try:
        import rapidocr  # noqa: F401
    except ImportError as error:
        print(json.dumps({"error": "rapidocr is not installed in %s: %s" % (sys.executable, error)}), flush=True)
        return
    for request in sys.stdin:
        try:
            asked = json.loads(request)
            reply = {"lines": read(asked["path"], int(asked["side"]))}
        except Exception as error:  # one bad picture must not end the reader
            reply = {"error": "%s: %s" % (type(error).__name__, error)}
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    main()
