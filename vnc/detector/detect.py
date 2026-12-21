#!/usr/bin/env python3
"""Icon detector for `wrangle vnc observe`: OmniParser's MIT icon_detect_v3 TorchScript model.

Runs at imgsz 1280 and prints JSON to stdout: [{"bbox":[x,y,w,h],"score":0.9}, ...] in image
pixels. Weights come from $WRANGLE_VNC_DETECTOR_WEIGHTS or --weights (never vendored here).

The YOLOv9 TorchScript preprocessing/decoding below follows microsoft/OmniParser's
util/yolov9.py (CC-BY-4.0, https://github.com/microsoft/OmniParser); the icon_detect_v3 weights
are MIT-licensed. No ultralytics (AGPL) code or model is used.
"""
import argparse
import json
import os
import sys
from pathlib import Path

import numpy as np
import torch
from PIL import Image
from torchvision.ops import batched_nms

STRIDES = (8, 16, 32)


def pick_device(name: str) -> torch.device:
    if name != "auto":
        return torch.device(name)
    if torch.backends.mps.is_available():
        return torch.device("mps")
    if torch.cuda.is_available():
        return torch.device("cuda")
    return torch.device("cpu")


def normalize_size(size: int) -> int:
    return ((int(size) + 31) // 32) * 32


def preprocess(image: Image.Image, imgsz: int, device: torch.device):
    target = normalize_size(imgsz)
    image_width, image_height = image.size
    scale = min(target / image_width, target / image_height)
    resized_width = int(image_width * scale)
    resized_height = int(image_height * scale)
    pad_left = (target - resized_width) // 2
    pad_top = (target - resized_height) // 2
    resized = image.resize((resized_width, resized_height), Image.Resampling.LANCZOS)
    padded = Image.new("RGB", (target, target), (114, 114, 114))
    padded.paste(resized, (pad_left, pad_top))
    array = np.asarray(padded, dtype=np.float32).transpose(2, 0, 1) / 255.0
    tensor = torch.from_numpy(array).unsqueeze(0).to(device)
    return tensor, scale, pad_left, pad_top


def decode(outputs, device: torch.device):
    class_logits = []
    decoded_boxes = []
    for output_index, stride in zip(range(0, len(outputs), 2), STRIDES):
        layer_logits, layer_distances = outputs[output_index : output_index + 2]
        batch_size, _, height, width = layer_logits.shape
        layer_logits = layer_logits.permute(0, 2, 3, 1).reshape(
            batch_size, -1, layer_logits.shape[1]
        )
        layer_distances = (
            layer_distances.permute(0, 2, 3, 1).reshape(batch_size, -1, 4) * stride
        )
        grid_y, grid_x = torch.meshgrid(
            torch.arange(height, device=device),
            torch.arange(width, device=device),
            indexing="ij",
        )
        anchors = (torch.stack((grid_x, grid_y), dim=-1).reshape(-1, 2) + 0.5) * stride
        left_top, right_bottom = layer_distances.chunk(2, dim=-1)
        decoded_boxes.append(torch.cat((anchors - left_top, anchors + right_bottom), dim=-1))
        class_logits.append(layer_logits)
    return torch.cat(class_logits, dim=1).sigmoid(), torch.cat(decoded_boxes, dim=1)


@torch.inference_mode()
def detect(
    image_path: Path,
    weights: Path,
    device: torch.device,
    imgsz: int,
    conf: float,
    iou: float,
    max_det: int,
):
    image = Image.open(image_path).convert("RGB")
    width, height = image.size
    model = torch.jit.load(str(weights), map_location=device).eval()
    tensor, scale, pad_left, pad_top = preprocess(image, imgsz, device)
    with torch.jit.optimized_execution(False):
        outputs = model(tensor)
    class_scores, boxes = decode(outputs, device)
    scores, class_ids = class_scores[0].max(dim=-1)
    valid = scores > conf
    scores = scores[valid]
    class_ids = class_ids[valid]
    boxes = boxes[0][valid]
    boxes[:, [0, 2]] = (boxes[:, [0, 2]] - pad_left) / scale
    boxes[:, [1, 3]] = (boxes[:, [1, 3]] - pad_top) / scale
    keep = batched_nms(boxes, scores, class_ids, iou)[:max_det]
    boxes = boxes[keep]
    scores = scores[keep]
    boxes[:, [0, 2]] = boxes[:, [0, 2]].clamp(0, width)
    boxes[:, [1, 3]] = boxes[:, [1, 3]].clamp(0, height)

    results = []
    for box, score in zip(boxes.tolist(), scores.tolist()):
        x1, y1, x2, y2 = box
        left, top = int(round(x1)), int(round(y1))
        right, bottom = int(round(x2)), int(round(y2))
        if right <= left or bottom <= top:
            continue
        results.append(
            {"bbox": [left, top, right - left, bottom - top], "score": round(float(score), 4)}
        )
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", help="framebuffer PNG to detect icons in")
    parser.add_argument(
        "--weights",
        default=os.environ.get("WRANGLE_VNC_DETECTOR_WEIGHTS"),
        help="icon_detect_v3/model.pt (default: $WRANGLE_VNC_DETECTOR_WEIGHTS)",
    )
    parser.add_argument("--imgsz", type=int, default=1280)
    parser.add_argument("--conf", type=float, default=0.05)
    parser.add_argument("--iou", type=float, default=0.1)
    parser.add_argument("--max-det", type=int, default=300)
    parser.add_argument("--device", default="auto", help="auto, mps, cuda or cpu")
    args = parser.parse_args()

    if not args.weights:
        parser.error("set WRANGLE_VNC_DETECTOR_WEIGHTS or pass --weights PATH")
    weights = Path(args.weights).expanduser()
    if not weights.is_file():
        parser.error(f"weights not found: {weights}")
    image = Path(args.image)
    if not image.is_file():
        parser.error(f"image not found: {image}")

    device = pick_device(args.device)
    results = detect(
        image, weights, device, args.imgsz, args.conf, args.iou, args.max_det
    )
    print(json.dumps(results))
    return 0


if __name__ == "__main__":
    sys.exit(main())
