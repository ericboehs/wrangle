# VNC icon detector

`wrangle vnc observe` can add icon and control boxes to Apple Vision's OCR refs with an optional
external detector. The Swift binary has no Python dependency: when `$WRANGLE_VNC_DETECTOR` is set,
`observe` writes the framebuffer PNG to a mode-600 temp file and runs `<command> <png>` with a 10 s
timeout concurrently with Vision OCR, parses `[{"bbox":[x,y,w,h],"score":0.9}, ...]` from stdout
(pixels, origin top-left), and merges the boxes with Vision's lines. If the command fails or times
out, observe prints one note to stderr and falls back to Vision-only. Unset means Vision-only,
unchanged. Set `WRANGLE_VNC_TIMING=1` to print a one-line `timing: frame ... vision ... png ...
detector ... merge ... total ...` breakdown to stderr.

`detect.py` is a small CLI around Microsoft OmniParser's **`icon_detect_v3`** YOLOv9-E TorchScript
detector: it runs at `imgsz 1280` and prints that JSON list. It keeps a resident server so the
~3 s torch import and weight load happen once, not on every observe:

- **Client mode** (`detect.py <png>`, the default) imports only the Python standard library. It
  connects to a Unix socket at `$WRANGLE_HOME/vnc/detector.sock` (default
  `~/.wrangle/vnc/detector.sock`; the `vnc/` directory is mode 700 and the socket mode 600), sends
  the image path and detector options as one JSON line, and prints the JSON reply. If no server
  answers, it starts `detect.py --serve` detached (`start_new_session`) with output appended to
  `$WRANGLE_HOME/vnc/detector.log`, waits up to 15 s for the socket, and asks again. A stale socket
  file (connect fails) is unlinked and replaced. The request carries the resolved weights path; a
  server loaded with different weights replies `weights_mismatch` and exits, and the client starts
  a fresh server with the requested weights. If the server still cannot answer, the client falls
  back to loading the model in-process for that call.
- **Serve mode** (`detect.py --serve`) loads torch and the weights once, then answers requests one
  at a time. It exits after `$WRANGLE_VNC_DETECTOR_IDLE` seconds without a request (default 900),
  removes its socket on exit, and refuses to replace a live server (while replacing a stale socket
  at startup).
- `WRANGLE_VNC_DETECTOR_FAKE=1` makes serve mode return canned boxes without importing torch,
  numpy or PIL, so the Python tests run with the system `python3`.

Warm observe with the resident detector is about the same as Vision-only on the Omarchy VM
(0.55 s vs 0.21–0.23 s warm, Vision and the detector overlap) and within ~0.7 s on the 3200x2000
macOS guest (1.43–1.60 s vs 0.91–0.93 s, dominated by frame transfer and PNG encode). The first
call after the server exits pays the load (~3.1 s on Omarchy, ~4.7 s on macOS), and the server
uses ~650–680 MB RSS while running.

## Licence

- `icon_detect_v3` weights (folder `LICENSE` and model card in `microsoft/OmniParser-v2.0`): **MIT**.
- The inference code in `detect.py` follows OmniParser's `util/yolov9.py`, whose repository
  `LICENSE` is **CC-BY-4.0** (attribution required; the README badge says MIT but the LICENSE file
  is CC-BY-4.0).
- Do **not** use the older `icon_detect` (YOLOv8) weights or the `ultralytics` package: both are
  AGPL-3.0. `icon_detect_v3` is self-contained TorchScript and needs no `ultralytics`.
- Weights are **not vendored** in this repository.

## Setup

Python 3.12 venv with `uv`, pinned to the versions from the OmniParser evaluation (`setup.sh`):

```bash
uv venv --python 3.12 ~/.wrangle/vnc-detector-venv
uv pip install --python ~/.wrangle/vnc-detector-venv/bin/python \
  "torch==2.9.0" \
  "torchvision==0.24.0" \
  "numpy==1.26.4" \
  "pillow==13.0.0"

# torch 2.16 removed torch.jit.load(), which icon_detect_v3/model.pt needs; keep torch==2.9.0.

mkdir -p ~/.wrangle/vnc-detector/icon_detect_v3
BASE="https://huggingface.co/microsoft/OmniParser-v2.0/resolve/main"
curl -fsSL "$BASE/icon_detect_v3/model.pt"  -o ~/.wrangle/vnc-detector/icon_detect_v3/model.pt
curl -fsSL "$BASE/icon_detect_v3/LICENSE"  -o ~/.wrangle/vnc-detector/icon_detect_v3/LICENSE
```

Then point wrangle at the detector (either in the environment or in your shell profile):

```bash
export WRANGLE_VNC_DETECTOR_WEIGHTS="$HOME/.wrangle/vnc-detector/icon_detect_v3/model.pt"
export WRANGLE_VNC_DETECTOR="$HOME/.wrangle/vnc-detector-venv/bin/python $PWD/vnc/detector/detect.py"
wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass observe --shot /tmp/obs.png
```

`detect.py` accepts the image path as its last argument (wrangle appends it), and takes weights from
`$WRANGLE_VNC_DETECTOR_WEIGHTS` or `--weights PATH`. Other options: `--imgsz 1280` (default),
`--conf 0.05`, `--iou 0.1`, `--max-det 300`, `--device auto|mps|cuda|cpu`. Run
`detect.py --serve` directly to start the resident server in the foreground (the client starts it
detached automatically). The server log is `$WRANGLE_HOME/vnc/detector.log`.

## Tests

The Python client/server tests use the fake model and the standard library only:

```bash
python3 -m unittest discover -s vnc/detector -p 'test_*.py'
# or
bundle exec rake detector_test
```

They cover server start, reuse across calls, idle timeout exit and socket removal, stale-socket
recovery, weights-mismatch restart, and refusing to replace a live server. The Swift merge tests
(`swift test --package-path vnc`) cover the big-box filter: detector boxes with no OCR text inside
that cover more than 8% of the screen are dropped as noise (`HybridMerge.defaultMaxEmptyBoxAreaFraction`,
configurable via `maxEmptyBoxAreaFraction`).
