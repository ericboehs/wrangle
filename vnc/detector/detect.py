#!/usr/bin/env python3
"""Icon detector for `wrangle vnc observe`: OmniParser's MIT icon_detect_v3 TorchScript model.

Client mode (default): `detect.py <png>` uses only the standard library. It asks a resident
server on a Unix socket at $WRANGLE_HOME/vnc/detector.sock (default ~/.wrangle/vnc/detector.sock),
starting `detect.py --serve` detached if none is running, and prints the JSON reply:
[{"bbox":[x,y,w,h],"score":0.9}, ...] in image pixels. If the server cannot be reached it falls
back to loading the model in-process for that call.

Serve mode (`detect.py --serve`) loads torch and the weights once, answers requests one at a time,
and exits after $WRANGLE_VNC_DETECTOR_IDLE seconds without a request (default 900).

Weights come from $WRANGLE_VNC_DETECTOR_WEIGHTS or --weights (never vendored here).

The YOLOv9 TorchScript preprocessing/decoding below follows microsoft/OmniParser's
util/yolov9.py (CC-BY-4.0, https://github.com/microsoft/OmniParser); the icon_detect_v3 weights
are MIT-licensed. No ultralytics (AGPL) code or model is used.
"""
from __future__ import annotations

import argparse
import json
import os
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path

STRIDES = (8, 16, 32)
SOCKET_NAME = "detector.sock"
LOG_NAME = "detector.log"
DEFAULT_IDLE = 900.0
START_TIMEOUT = 15.0
REQUEST_TIMEOUT = 120.0
FAKE_BOXES = [{"bbox": [10, 20, 30, 40], "score": 0.9}]

# Loaded lazily so client mode (and fake serve mode) import only the standard library.
np = None
torch = None
Image = None
batched_nms = None


def vnc_dir() -> Path:
    home = os.environ.get("WRANGLE_HOME") or str(Path.home() / ".wrangle")
    return Path(home) / "vnc"


def socket_path() -> Path:
    return vnc_dir() / SOCKET_NAME


def log_path() -> Path:
    return vnc_dir() / LOG_NAME


def ensure_vnc_dir() -> Path:
    directory = vnc_dir()
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    try:
        os.chmod(directory, 0o700)
    except OSError:
        pass
    return directory


def log(message: str) -> None:
    try:
        path = ensure_vnc_dir() / LOG_NAME
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} {message}\n")
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass
    except OSError:
        pass


def fake_enabled() -> bool:
    return bool(os.environ.get("WRANGLE_VNC_DETECTOR_FAKE"))


def idle_timeout() -> float:
    raw = os.environ.get("WRANGLE_VNC_DETECTOR_IDLE")
    if not raw:
        return DEFAULT_IDLE
    try:
        value = float(raw)
    except ValueError:
        return DEFAULT_IDLE
    return value if value > 0 else DEFAULT_IDLE


def resolve_weights(raw: str) -> Path:
    return Path(raw).expanduser().resolve()


def _load_modules() -> None:
    global np, torch, Image, batched_nms
    if torch is not None:
        return
    import numpy as _np
    import torch as _torch
    from PIL import Image as _Image
    from torchvision.ops import batched_nms as _batched_nms

    np = _np
    torch = _torch
    Image = _Image
    batched_nms = _batched_nms


def pick_device(name: str):
    _load_modules()
    if name != "auto":
        return torch.device(name)
    if torch.backends.mps.is_available():
        return torch.device("mps")
    if torch.cuda.is_available():
        return torch.device("cuda")
    return torch.device("cpu")


def normalize_size(size: int) -> int:
    return ((int(size) + 31) // 32) * 32


def preprocess(image, imgsz: int, device):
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


def decode(outputs, device):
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


def load_model(weights: Path, device_name: str):
    _load_modules()
    device = pick_device(device_name)
    model = torch.jit.load(str(weights), map_location=device).eval()
    return model, device


def detect(
    image_path: Path,
    model,
    device,
    imgsz: int,
    conf: float,
    iou: float,
    max_det: int,
):
    image = Image.open(image_path).convert("RGB")
    width, height = image.size
    tensor, scale, pad_left, pad_top = preprocess(image, imgsz, device)
    with torch.inference_mode(), torch.jit.optimized_execution(False):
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


def _fake_detect() -> list[dict]:
    return [dict(box) for box in FAKE_BOXES]


# MARK: - server


def _socket_live(path: Path) -> bool:
    probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    probe.settimeout(0.3)
    try:
        probe.connect(str(path))
        return True
    except OSError:
        return False
    finally:
        probe.close()


def _socket_identity(path: Path):
    try:
        stat = os.stat(path)
        return (stat.st_dev, stat.st_ino)
    except OSError:
        return None


def _read_request(conn: socket.socket) -> dict | None:
    data = bytearray()
    while b"\n" not in data:
        chunk = conn.recv(65536)
        if not chunk:
            break
        data.extend(chunk)
        if len(data) > 1024 * 1024:
            raise ValueError("request too large")
    line = bytes(data).split(b"\n", 1)[0].strip()
    if not line:
        return None
    request = json.loads(line.decode("utf-8"))
    if not isinstance(request, dict):
        raise ValueError("request must be a JSON object")
    return request


def _send_reply(conn: socket.socket, reply) -> None:
    payload = json.dumps(reply, separators=(",", ":")).encode("utf-8") + b"\n"
    conn.sendall(payload)


def serve(args, weights: Path) -> int:
    sock = socket_path()
    ensure_vnc_dir()

    # A live server wins; a stale socket file is unlinked and replaced.
    if sock.exists() or sock.is_symlink():
        if _socket_live(sock):
            log(f"server already running pid={os.getpid()}; exiting")
            return 0
        try:
            sock.unlink()
        except FileNotFoundError:
            pass

    fake = fake_enabled()
    model = None
    device = None
    started = time.monotonic()
    if fake:
        log(f"loaded fake model pid={os.getpid()} weights={weights} in {time.monotonic() - started:.3f}s")
    else:
        try:
            model, device = load_model(weights, args.device)
        except Exception as exc:  # noqa: BLE001 - reported in the log, client falls back
            log(f"failed to load weights={weights} pid={os.getpid()}: {exc}")
            raise
        log(f"loaded weights={weights} device={device} pid={os.getpid()} in {time.monotonic() - started:.3f}s")

    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    identity = None
    try:
        try:
            listener.bind(str(sock))
        except OSError:
            if _socket_live(sock):
                log(f"lost bind race to another server pid={os.getpid()}; exiting")
                return 0
            try:
                sock.unlink()
            except FileNotFoundError:
                pass
            listener.bind(str(sock))
        os.chmod(sock, 0o600)
        listener.listen(16)
        identity = _socket_identity(sock)
        log(f"serving pid={os.getpid()} weights={weights} socket={sock}")

        def stop(_signum, _frame):
            raise SystemExit(0)

        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)

        idle = idle_timeout()
        last = time.monotonic()
        while True:
            remaining = idle - (time.monotonic() - last)
            if remaining <= 0:
                log(f"idle timeout after {idle:.3f}s pid={os.getpid()}; exiting")
                break
            listener.settimeout(remaining)
            try:
                conn, _ = listener.accept()
            except socket.timeout:
                continue
            except InterruptedError:
                continue
            with conn:
                conn.settimeout(REQUEST_TIMEOUT)
                try:
                    request = _read_request(conn)
                except Exception as exc:  # noqa: BLE001
                    _send_reply(conn, {"error": "bad_request", "message": str(exc)})
                    last = time.monotonic()
                    continue
                if request is None:
                    continue
                last = time.monotonic()

                requested = request.get("weights")
                if requested:
                    requested_weights = resolve_weights(str(requested))
                    if requested_weights != weights:
                        _send_reply(
                            conn,
                            {
                                "error": "weights_mismatch",
                                "weights": str(weights),
                                "pid": os.getpid(),
                            },
                        )
                        log(
                            f"weights mismatch pid={os.getpid()} serving={weights} "
                            f"requested={requested_weights}; exiting"
                        )
                        break

                image_raw = request.get("image")
                if not image_raw:
                    _send_reply(conn, {"error": "bad_request", "message": "missing image"})
                    continue
                image = Path(str(image_raw))
                if not image.is_file():
                    _send_reply(conn, {"error": "bad_request", "message": f"image not found: {image}"})
                    continue
                try:
                    infer_started = time.monotonic()
                    if fake:
                        results = _fake_detect()
                    else:
                        results = detect(
                            image,
                            model,
                            device,
                            int(request.get("imgsz", args.imgsz)),
                            float(request.get("conf", args.conf)),
                            float(request.get("iou", args.iou)),
                            int(request.get("max_det", args.max_det)),
                        )
                    infer_elapsed = time.monotonic() - infer_started
                    _send_reply(conn, results)
                    log(
                        f"detect pid={os.getpid()} image={image} infer={infer_elapsed:.3f}s "
                        f"boxes={len(results)}"
                    )
                except Exception as exc:  # noqa: BLE001 - client falls back in-process
                    log(f"detect failed pid={os.getpid()} image={image}: {exc}")
                    try:
                        _send_reply(conn, {"error": "detect_failed", "message": str(exc)})
                    except OSError:
                        pass
                last = time.monotonic()
    finally:
        try:
            listener.close()
        except OSError:
            pass
        # Only remove the socket if it is still ours, so a replacement server's socket survives.
        if identity is not None and _socket_identity(sock) == identity:
            try:
                sock.unlink()
            except OSError:
                pass
    return 0


# MARK: - client


def _request(sock: Path, payload: dict, timeout: float = REQUEST_TIMEOUT):
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    connection.settimeout(timeout)
    try:
        connection.connect(str(sock))
        connection.sendall(json.dumps(payload, separators=(",", ":")).encode("utf-8") + b"\n")
        data = bytearray()
        while b"\n" not in data:
            chunk = connection.recv(65536)
            if not chunk:
                break
            data.extend(chunk)
            if len(data) > 32 * 1024 * 1024:
                raise ValueError("reply too large")
    finally:
        connection.close()
    line = bytes(data).split(b"\n", 1)[0].strip()
    if not line:
        raise ConnectionError("empty reply from detector server")
    return json.loads(line.decode("utf-8"))


def _spawn_server(args, weights: Path) -> subprocess.Popen:
    directory = ensure_vnc_dir()
    log_file = directory / LOG_NAME
    command = [
        sys.executable,
        os.path.abspath(__file__),
        "--serve",
        "--weights",
        str(weights),
        "--imgsz",
        str(args.imgsz),
        "--conf",
        str(args.conf),
        "--iou",
        str(args.iou),
        "--max-det",
        str(args.max_det),
        "--device",
        str(args.device),
    ]
    with open(log_file, "ab") as handle:
        try:
            os.chmod(log_file, 0o600)
        except OSError:
            pass
        return subprocess.Popen(
            command,
            stdin=subprocess.DEVNULL,
            stdout=handle,
            stderr=handle,
            start_new_session=True,
            close_fds=True,
        )


def _wait_for_socket(sock: Path, process: subprocess.Popen | None, timeout: float) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if sock.exists():
            probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            probe.settimeout(0.3)
            try:
                probe.connect(str(sock))
                return True
            except OSError:
                pass
            finally:
                probe.close()
        if process is not None and process.poll() is not None:
            # Another client may have won the startup race and be serving on the socket.
            return sock.exists() and _socket_live(sock)
        time.sleep(0.05)
    return False


def _wait_pid_exit(pid, timeout: float) -> None:
    if not isinstance(pid, int) or pid <= 0:
        return
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            os.kill(pid, 0)
        except (ProcessLookupError, PermissionError):
            return
        time.sleep(0.05)


def _ask_server(args, weights: Path, payload: dict) -> list:
    sock = socket_path()
    spawned = False
    for _ in range(4):
        try:
            reply = _request(sock, payload)
        except (OSError, ConnectionError) as exc:
            if not spawned and (sock.exists() or sock.is_symlink()):
                # No server answered on the socket file: it is stale, so replace it.
                try:
                    sock.unlink()
                except OSError:
                    pass
            if spawned:
                raise RuntimeError(f"server did not answer: {exc}") from exc
            process = _spawn_server(args, weights)
            spawned = True
            if not _wait_for_socket(sock, process, START_TIMEOUT):
                raise RuntimeError("server did not start in time") from exc
            continue
        except (ValueError, json.JSONDecodeError) as exc:
            raise RuntimeError(f"server returned invalid reply: {exc}") from exc

        if isinstance(reply, dict):
            error = reply.get("error")
            if error == "weights_mismatch":
                _wait_pid_exit(reply.get("pid"), 5.0)
                try:
                    sock.unlink()
                except OSError:
                    pass
                process = _spawn_server(args, weights)
                if not _wait_for_socket(sock, process, START_TIMEOUT):
                    raise RuntimeError("server did not restart after weights change")
                continue
            raise RuntimeError(str(reply.get("message") or error or "server error"))
        if not isinstance(reply, list):
            raise RuntimeError("server returned invalid JSON")
        return reply
    raise RuntimeError("server retries exhausted")


def detect_in_process(image: Path, weights: Path, args) -> list:
    if fake_enabled():
        return _fake_detect()
    model, device = load_model(weights, args.device)
    return detect(image, model, device, args.imgsz, args.conf, args.iou, args.max_det)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", nargs="?", help="framebuffer PNG to detect icons in")
    parser.add_argument(
        "--serve",
        action="store_true",
        help="run the resident detector server (loads the model once)",
    )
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
    weights = resolve_weights(args.weights)
    if not weights.is_file():
        parser.error(f"weights not found: {weights}")

    if args.serve:
        return serve(args, weights)

    if not args.image:
        parser.error("image is required (or pass --serve)")
    image = Path(args.image).expanduser().resolve()
    if not image.is_file():
        parser.error(f"image not found: {image}")

    payload = {
        "cmd": "detect",
        "image": str(image),
        "weights": str(weights),
        "imgsz": args.imgsz,
        "conf": args.conf,
        "iou": args.iou,
        "max_det": args.max_det,
        "device": args.device,
    }
    try:
        results = _ask_server(args, weights, payload)
    except Exception as exc:  # noqa: BLE001 - fall back to loading the model in-process
        print(
            f"detect.py: detector server unavailable ({exc}); running in-process",
            file=sys.stderr,
        )
        results = detect_in_process(image, weights, args)
    print(json.dumps(results))
    return 0


if __name__ == "__main__":
    sys.exit(main())
