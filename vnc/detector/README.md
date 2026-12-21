# VNC icon detector

`wrangle vnc observe` can add icon and control boxes to Apple Vision's OCR refs with an optional
external detector. The Swift binary has no Python dependency: when `$WRANGLE_VNC_DETECTOR` is set,
`observe` writes the framebuffer PNG to a mode-600 temp file, runs `<command> <png>` with a 10 s
timeout, parses `[{"bbox":[x,y,w,h],"score":0.9}, ...]` from stdout (pixels, origin top-left), and
merges the boxes with Vision's lines. If the command fails or times out, observe prints one note to
stderr and falls back to Vision-only. Unset means Vision-only, unchanged.

`detect.py` is a small CLI around Microsoft OmniParser's **`icon_detect_v3`** YOLOv9-E TorchScript
detector: it runs at `imgsz 1280` and prints that JSON list.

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
`--conf 0.05`, `--iou 0.1`, `--max-det 300`, `--device auto|mps|cuda|cpu`.
