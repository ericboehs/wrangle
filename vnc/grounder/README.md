# VNC grounder

`wrangle vnc ground DESCRIPTION [--shot OUT.png] [--click]` asks a local GUI-grounding vision model
where something is on the remote screen. It grabs the VNC framebuffer, resizes it to 1280 px wide,
encodes it as a JPEG data URL, and POSTs it to an OpenAI-compatible `/chat/completions` endpoint
with the Holo localization prompt (0–1000 point grid, temperature 0, `max_tokens` 32, thinking
off, 30 s timeout). The reply's point is parsed in VNCCore, mapped to framebuffer pixels, and
printed:

```
$ WRANGLE_VNC_GROUNDER=http://127.0.0.1:8090/v1 \
  wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass \
  ground "the Calculator icon in the Dock" --shot /tmp/close.png
point 1592,1837  (model 512,230 of 1000; 0.71 s)
shot /tmp/close.png
```

`--shot` writes a close-up crop (about 25% of the framebuffer width) with a red dot on the point;
check it before clicking. `--click` clicks the point using the same RFB input path and Apple-session
delay as `click`. Exit codes: 0 ok, 2 usage/missing config, 4 no point parsed (the model's text is
printed), 5 connect/auth/protocol failure.

## Settings (environment only)

| Variable | |
|---|---|
| `WRANGLE_VNC_GROUNDER` | **Required.** OpenAI-compatible base URL, e.g. `http://127.0.0.1:8090/v1` |
| `WRANGLE_VNC_GROUNDER_MODEL` | Optional. Default `mlx-community/Holo-3.1-4B-4bit` |
| `WRANGLE_VNC_GROUNDER_KEY` | Optional. Sent as `Authorization: Bearer KEY` when set |

The pi `vnc` tool only offers its `ground` action when `WRANGLE_VNC_GROUNDER` is set, and never
shows the URL, model name or key to the model. The model is a 4B model evaluated at ~0.72 s and
84.7% hit rate on 59 mixed desktop targets; it is weak on tiny terminal text and closely spaced
window controls.

## Server on an Apple Silicon Mac

The server is `mlx_vlm.server` from [mlx-vlm](https://github.com/Blaizzy/mlx-vlm), running
`mlx-community/Holo-3.1-4B-4bit` (Apache-2.0, ~2.8 GB) on Apple Silicon with MLX. Tested with
mlx-vlm 0.8.5 / mlx 0.33.0.

```bash
cd vnc/grounder
uv venv
uv pip install --python .venv/bin/python mlx-vlm
./serve.sh
```

`serve.sh` runs, from its own directory:

```bash
.venv/bin/mlx_vlm.server \
  --model mlx-community/Holo-3.1-4B-4bit \
  --host 127.0.0.1 --port 8090
```

(Override with `WRANGLE_VNC_GROUNDER_MODEL`, `MLX_VLM_HOST`, `MLX_VLM_PORT` or `MLX_VLM_VENV`; pass
extra flags after the script name. Set `HF_HOME` to keep the Hugging Face cache somewhere specific,
e.g. `HF_HOME=~/tmp/ondevice-vision/hf-cache ./serve.sh`.) The first start downloads the model. To
require a bearer token, add `--api-key <secret>` and set the same value in
`WRANGLE_VNC_GROUNDER_KEY`. Bind to loopback (`127.0.0.1`) and reach it over an SSH tunnel rather
than exposing it on the network.

## Reaching it from another Mac

If the server runs on `gfew` and wrangle runs on `e14`, open a tunnel:

```bash
ssh -o ClearAllForwardings=no -f -N -L 127.0.0.1:8090:127.0.0.1:8090 gfew
```

Then set:

```bash
export WRANGLE_VNC_GROUNDER=http://127.0.0.1:8090/v1
```

**Moving the grounder to another Mac (for example an M5 Ultra) is one endpoint change**: run
`serve.sh` there, tunnel its port to the same local port (or use its LAN address), and change
`WRANGLE_VNC_GROUNDER` to point at it. Nothing in wrangle is tied to `gfew` or mlx-vlm; any
OpenAI-compatible chat completions endpoint that accepts an `image_url` data URL works.

Stop the tunnel when done (`pkill -f "ssh .*-L 127.0.0.1:8090:127.0.0.1:8090"`) and stop the
server process. Only send VM framebuffer screenshots to the grounder host.
