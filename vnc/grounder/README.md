# VNC grounder

`wrangle vnc ground DESCRIPTION [--shot OUT.png] [--click] [--escalate auto|always|never]` asks a
local GUI-grounding vision model where something is on the remote screen. It grabs the VNC
framebuffer, resizes it to 1280 px wide by default, encodes it as a JPEG data URL, and POSTs it to
an OpenAI-compatible `/chat/completions` endpoint with the Holo localization prompt (0–1000 point
grid, temperature 0, `max_tokens` 32, thinking off, 30 s timeout). The reply's point is parsed in
VNCCore, mapped to framebuffer pixels, and printed:

```
$ WRANGLE_VNC_GROUNDER=http://127.0.0.1:8090/v1 \
  wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass \
  ground "the Calculator icon in the Dock" --shot /tmp/close.png
point 1592,1837  (model 512,230 of 1000; width 1280; holo-3.1-4b; 0.71 s)
ref 12  [icon]  at 1575,1815 35x35
shot /tmp/close.png
```

The point line reports the width actually sent (never wider than the native framebuffer), which
model answered and why, and how long that model's request took.

## Escalation

After the first point, ground runs the same Vision OCR + optional icon detector ref building that
`observe` uses on the same framebuffer and checks whether the point falls inside any ref box (text
or `[icon]`), with a 1% of screen width tolerance (`RefResolver.hit` in VNCCore). If it lands on
nothing and `WRANGLE_VNC_GROUNDER_ESCALATE` is set, ground asks that endpoint with the same image
and prompt and uses its point. `--escalate` selects the policy: `auto` (default) escalates only
when the first point hits no ref, `always` always asks the escalation endpoint (it must be set),
and `never` skips it. The point line names the answering model and reason, for example:

```
point 2830,35  (model 884,18 of 1000; width 1280; holo4-35b escalated: holo-3.1-4b point hit no ref; 0.96 s)
ref 7  [icon]  at 2810,5 70x60
```

The ref the final point landed on is printed when there is one, and the refs are saved to the
observe state so `click --ref N` works after `ground`. `--shot` and `--click` use the final point.
With no detector configured, icons often have no ref, so `auto` escalates more often (on any icon
target the 4B's point usually lands on nothing); set the detector or pass `--escalate never` to
keep it to one model.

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
| `WRANGLE_VNC_GROUNDER_WIDTH` | Optional. Integer 320–4096; default 1280 (`Grounder.defaultWidth`); never upscaled past the native framebuffer width |
| `WRANGLE_VNC_GROUNDER_CLOSEUP` | Optional. `0` turns off the second look. By default the model is asked again about a quarter of the screen each way around its first point: 53 of 59 targets instead of 48, for about 0.6 s more |
| `WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH` | Optional. Width for the escalation model; default 1600 (`Grounder.defaultEscalateWidth`): Holo4-35B-A3B scored 94.9% at 1600 px vs 86.4% at 1280 in the sweep |
| `WRANGLE_VNC_GROUNDER_ESCALATE` | Optional. Second OpenAI-compatible base URL, e.g. `http://127.0.0.1:8091/v1`; enables escalation |
| `WRANGLE_VNC_GROUNDER_ESCALATE_MODEL` | Optional. Default `mlx-community/Holo4-35B-A3B-4bit` |
| `WRANGLE_VNC_GROUNDER_ESCALATE_KEY` | Optional. Sent as `Authorization: Bearer KEY` to the escalation endpoint when set |

The pi `vnc` tool only offers its `ground` action when `WRANGLE_VNC_GROUNDER` is set, and never
shows the URL, model name or key to the model. The model is a 4B model that found 53 of 59 mixed
desktop targets (90%) in about 1.3 s with its second look, and 48 in 0.7 s without; it is weak on
tiny terminal text and closely spaced window controls.

## Two servers on an Apple Silicon Mac

The server is `mlx_vlm.server` from [mlx-vlm](https://github.com/Blaizzy/mlx-vlm) on Apple Silicon
with MLX. Tested with mlx-vlm 0.8.5 / mlx 0.33.0. Run two: the fast 4B on port 8090 and the
escalation 35B MoE on port 8091. Together they need roughly **4.4 GB + 21.7 GB** of MLX memory
(~26 GB), so a 32 GB Mac is tight and a 64 GB Mac is comfortable.

```bash
cd vnc/grounder
uv venv
uv pip install --python .venv/bin/python mlx-vlm
./serve.sh                                    # 4B on 127.0.0.1:8090
WRANGLE_VNC_GROUNDER_MODEL=mlx-community/Holo4-35B-A3B-4bit MLX_VLM_PORT=8091 ./serve.sh
```

`serve.sh` runs, from its own directory:

```bash
.venv/bin/mlx_vlm.server \
  --model mlx-community/Holo-3.1-4B-4bit \
  --host 127.0.0.1 --port 8090
```

and the escalation server is the same with:

```bash
.venv/bin/mlx_vlm.server \
  --model mlx-community/Holo4-35B-A3B-4bit \
  --host 127.0.0.1 --port 8091
```

The 4B (`Holo-3.1-4B-4bit`, Apache-2.0, ~2.8 GB on disk) scored 84.7% at 0.72 s on 59 mixed
desktop targets; the 35B MoE (`Holo4-35B-A3B-4bit`, Apache-2.0, ~20.4 GB on disk, 3B active) scored
86.4% overall and 93.8% on hard targets at 0.97 s, and is much better on tiny controls like
traffic-light buttons and menu-bar status items. See `~/tmp/ondevice-vision/moe/REPORT.md`.

(Override with `WRANGLE_VNC_GROUNDER_MODEL`, `MLX_VLM_HOST`, `MLX_VLM_PORT` or `MLX_VLM_VENV`; pass
extra flags after the script name. Set `HF_HOME` to keep the Hugging Face cache somewhere specific,
e.g. `HF_HOME=~/tmp/ondevice-vision/hf-cache ./serve.sh`.) The first start downloads the model. To
require a bearer token, add `--api-key <token>` and set the same value in the matching
`WRANGLE_VNC_GROUNDER_KEY` / `WRANGLE_VNC_GROUNDER_ESCALATE_KEY`. Bind to loopback (`127.0.0.1`)
and reach it over an SSH tunnel rather than exposing it on the network.

## Reaching it from another Mac

If the servers run on `gfew` and wrangle runs on `e14`, open a tunnel for both ports:

```bash
ssh -o ClearAllForwardings=no -f -N \
  -L 127.0.0.1:8090:127.0.0.1:8090 -L 127.0.0.1:8091:127.0.0.1:8091 gfew
```

Then set:

```bash
export WRANGLE_VNC_GROUNDER=http://127.0.0.1:8090/v1
export WRANGLE_VNC_GROUNDER_ESCALATE=http://127.0.0.1:8091/v1
```

**Moving the grounders to another Mac (for example an M5 Ultra) is just changing the URLs**: run
`serve.sh` there for both models, tunnel their ports to the same local ports (or use its LAN
address), and change `WRANGLE_VNC_GROUNDER` and `WRANGLE_VNC_GROUNDER_ESCALATE` to point at them.
Nothing in wrangle is tied to `gfew` or mlx-vlm; any OpenAI-compatible chat completions endpoint
that accepts an `image_url` data URL works.

Stop the tunnel when done (`pkill -f "ssh .*-L 127.0.0.1:8090:127.0.0.1:8090"`) and stop both
server processes. Only send VM framebuffer screenshots to the grounder host.
