# Linux driver for wrangle (Chromium over CDP on the coop Omarchy VM)

## Spike result (2026-12-20)

**It already works.** With the bench Chromium in the Omarchy VM listening on the guest's loopback
(`~/vms/omarchy/bench-chromium.sh` on coop) and two SSH hops to e14 (`127.0.0.1:9333`), today's
`--backend cdp` ran `open` (1.2 s), `observe`, `act` fill, `text`, annotated `screenshot`, a `steps`
batch with a contact sheet, and `color` against the Password Game unchanged. A pi agent using the
safari tool with `WRANGLE_CDP=127.0.0.1:9333` (this branch) reached Rule 5 on its own.

Because wrangle runs **on e14**, the macOS-only image work (annotate, mask, sheet, colors) keeps
running on the pictures Chromium sends back. **The ImageOps phase below is not needed** unless
wrangle itself moves into Linux. Still open: trusted CDP input, window and desktop screenshots, a
pointer overlay for videos, and a QEMU guest driver for the bench.

**Summary:** about **70% of today's code carries over as-is** for the browser path: the tool, session server, `page.js`, secrets and deciders. The DevTools transport is already built (`cdp_bridge.rb`, 887 lines). What's new is a thin Linux layer: input, screenshots, window placement, image operations and a QEMU guest driver. The macOS desktop (AX) stack (3,034 lines) doesn't carry over; it would need its own AT-SPI equivalent and isn't required for a browser bench.

```mermaid
flowchart LR
  subgraph host["e14 (Mac): pi + wrangle"]
    tool["safari tool / browser tool<br/>(extensions/*.ts)"] --> ss["SessionServer<br/>observe · act · steps · text · screenshot · color"]
    ss --> sess["Session (safari.rb)<br/>tabs, scopes, secrets, fill guard"]
    sess -->|backend=cdp| cdp["CdpBridge (exists)<br/>Runtime.evaluate page.js<br/>Page.captureScreenshot"]
    sess --> linux["Linux layer (new)<br/>Input · Shots · Windows · ImageOps"]
  end
  subgraph coop["coop: ~/vms/vm, QEMU/KVM"]
    qmp["QMP socket<br/>send-key · input-send-event"]
    vnc["VNC :5912<br/>vm shot"]
  end
  subgraph guest["Omarchy guest (Hyprland)"]
    chromium["Chromium<br/>--remote-debugging-port=127.0.0.1:9222"]
    tools["grim · wl-copy · hyprctl · wtype"]
  end
  cdp -->|"ssh -L 9222 (coop → guest :2223)"| chromium
  linux -->|ssh| tools
  linux -->|ssh coop| qmp
  linux -.->|fallback| vnc
```

### Layer by layer

| Layer | Today (macOS / Safari) | Linux (Omarchy VM) | Reuse |
|---|---|---|---|
| Tool and ops | `extensions/safari.ts`, `SessionServer` ops (observe, act, steps, text, screenshot, color, place, copy_secret) | same tool, `backend: cdp`; maybe renamed `browser` | **as-is** (~820 lines + TS) |
| Page model and actions | `page.js` / `bridge.js` / `snapshot.js` evaluated through Apple Events | the same JS through `Runtime.evaluate` (already done by `CdpBridge#evaluate`) | **as-is** (1,341) |
| Transport | `JxaBridge` (Apple Events) | `CdpBridge`: TCP or Unix socket, deadlines, fragmented frames, target listing | **exists** (887) |
| Tabs, scopes, secrets, fill guard, deciders, planner, skills | Ruby | unchanged | **as-is** (~3,700) |
| **Trusted input** | synthetic DOM events from `page.js`; real drag via `drag.swift` | **CDP `Input.dispatchMouseEvent` / `dispatchKeyEvent` / `insertText`**: real, `isTrusted` events, including drag, without OS tools | new, small (~150); **better than Safari** |
| Screenshot (page) | `screencapture` of the window plus masking | `Page.captureScreenshot` (exists), clip to the viewport | **exists** |
| Screenshot (window or desktop) | macOS window capture | in guest: `grim -g` (wlr-screencopy, Hyprland supports it); from host: `vm shot` over VNC as fallback | new (~60) |
| Annotate, mask, contact sheet, colors | Swift and CoreGraphics (`annotate`, `sheet`, `colors`) | **`ImageOps` interface**: Swift on macOS, ImageMagick (`magick`) or ruby-vips on Linux; secret rectangles still come from `page.js` | adapt (~250 new); the drawing logic is reused, the backend is new |
| Agent pointer and captions | `overlay.swift` (native window) | v1: shadow-DOM overlay injected over CDP (`pointer-events: none`, isolated world); v2: a Hyprland layer-shell surface (Quickshell) | new (~120) |
| Place / raise window | AppleScript bounds, raise before act | `hyprctl dispatch` (Hyprland 0.56 takes Lua: `hl.dispatch(...)`), or CDP `Browser.setWindowBounds`; Hyprland tiles, so `--side` maps to the split ratio | new (~80) |
| Clipboard and `copy-secret` | `clipboard.swift` | **`Input.insertText` types the secret straight into the focused field**: no clipboard and nothing for the model to see; `wl-copy` only if something needs a real paste | adapt (~40) |
| OCR | Vision (`ocr.swift`) | `tesseract` (optional; `text` covers most needs) | optional |
| Desktop apps (non-browser) | AX via `helper.swift` plus the desktop stack (3,034) | **AT-SPI2 over D-Bus** for reading, pressing and (GTK) setting text; VNC for keys and pointer. See [the probe](#at-spi-probe-on-omarchy-2026-12-21) | **not reused**; separate project, not needed for the browser bench |
| Bench guest | `TartGuestDriver` (251): start, exec, record | `QemuGuestDriver`: `vm use/start/stop`, `ssh -p 2223`, recording via `wf-recorder` in guest (or ffmpeg from VNC on coop), QMP input for lock screens | new (~250), same interface |

### Decisions to make

1. **Where wrangle runs.** Recommended: **on e14**, talking CDP through an SSH tunnel (`ssh -L 9222:127.0.0.1:9222 -J coop agent@127.0.0.1:2223`), so secrets and the pi session never touch the VM. Alternative: Ruby and wrangle inside the guest (closer to the Tart setup, more to install).
2. **Input path.** CDP `Input.*` for everything inside the browser (trusted, precise, no compositor dependency). QMP input only for outside the browser (lock screen, the Hyprland menu); in-guest `wtype`/`ydotool` only if a native-app driver ever happens.
3. **Image backend.** ImageMagick: simplest, already everywhere, slower. ruby-vips: fast and in-process, but adds a gem dependency. Start with `magick`, keep the interface swappable.
4. **Chromium profile.** A dedicated `--user-data-dir` with first-run prompts, Memory Saver and translate turned off, plus an ad blocker or `--host-rules` for ad hosts, so screenshots are clean and runs comparable.

### Phases

1. **Spike (½ day):** launch the bench Chromium with `--remote-debugging-port`, open the tunnel, run `wrangle open --backend cdp --cdp 127.0.0.1:9222 https://neal.fun/password-game/`, then `observe` and `act fill`. This checks how much already works.
2. **Trusted input (1 day):** route act and steps (click, fill, key, drag) through CDP `Input.*` when the backend is `cdp`; reuse the page.js targeting (rect, node) and the batch plumbing.
3. ~~**ImageOps (1 day):**~~ *(not needed while wrangle runs on e14)* move annotate, mask, sheet and colors behind an interface; Swift on macOS, `magick` on Linux; same tests with golden images.
4. **Linux shell bits (1 day):** `grim` window shots, `hyprctl` placement, an in-page pointer overlay, `insertText` for secrets.
5. **Bench (1–2 days):** `QemuGuestDriver`, plus `bench/run.rb --vm qemu:omarchy`, recording, and a Safari-on-Tart vs Chromium-on-Omarchy comparison of the Password Game.

**Risks:** Chromium and Safari differ in DOM and editing behavior (contenteditable, `execCommand`), so `page.js` paths tuned for WebKit may need branches. Wayland restricts global input and screenshots to compositor-approved tools (`grim` works on Hyprland; generic X11 tools don't). Updating to Hyprland 0.57 hits the virgl black-screen bug (hold it back).

## What to borrow from NVIDIA NOCA (read 2026-12-20)

[NOCA](https://github.com/NVIDIA/NOCA) (Apache-2.0) is NVIDIA's research toolkit for secure computer
use. Unlike wrangle it installs HTTPS "controller" services **inside** the target VM (Ubuntu via
Multipass, or your own machine over SSH) and runs the agent in a separate OpenShell sandbox. Its
semantic providers are the most useful part for us. Source notes and downloaded files:
`~/tmp/noca-notes/`.

### Linux AT-SPI semantic provider (`platforms/linux/semantic.py`, docs `linux-atspi-semantic-provider.md`)
- **Works on Wayland.** Semantic reads and actions travel over the accessibility D-Bus, not an input
  backend, so X11 and Wayland share one path. Readiness requires the `Atspi-2.0` typelib (PyGObject),
  the interactive user's `DBUS_SESSION_BUS_ADDRESS`, `DISPLAY` or `WAYLAND_DISPLAY`, and a registry
  with desktop index 0. It must run *inside* the desktop session and never starts a private bus or
  borrows another user's. For us: run the probe over `ssh` with the session's environment, exactly as
  `bench-chromium.sh` already does for Wayland.
- **Bounded traversal.** It reads the child count first, then asks only for the children that fit
  the remaining node budget. It enforces node, depth, text, field and an absolute monotonic deadline,
  resets AT-SPI's process-global timeout from the remaining deadline before every native call, and
  caps native children at 10,000. A partial subtree becomes an explicit `field_limit` frontier rather
  than silently missing. Same idea as our Safari snapshot budgets; copy the explicit frontier.
- **Refs are opaque tokens bound to one "look".** Each worker keeps at most **8** immutable looks; the
  ninth evicts the oldest. A token binds native objects and action indices to the look's provider and
  worker generation. Forged, stale or evicted tokens fail exact lookup, with **no fuzzy
  re-resolution**. This matches wrangle's `state` hash plus refs; add the 8-look history so a model
  can act on the previous observe.
- **Roots** are `accessible-id:<id>` or `window-token:<token>`, never a list position (list order
  changes).
- **Actions map to native capabilities only:** AT-SPI Action names → press/invoke, editable text →
  `set_text`, value → `set_value`, selection → `select`, and so on. Anything unmapped is refused, not
  emulated. Bounds are reported only when the element is both `visible` and `showing`, and **are never
  turned into pointer input**. Input with coordinates is a separate, visual path.
- **Protected values.** The `password text` role, or explicit password/protected attributes, mark an
  element protected: text and value come back `redacted`, native reads are skipped, and `set_text` is
  not offered. Same rule as wrangle's secret handling; reuse it.
- **Also:** a **macOS AX semantic provider** with the same contract (AXPress→press, settable
  AXValue→set_text, AXSecureTextField→redacted; a 1 s desktop discovery budget with a 50 ms AX probe per
  process), and a **Windows UIA provider** (pattern mapping, `IsPassword`→protected, the same 8-look
  rule). Their macOS desktop-discovery budget is worth copying into `desktop_observation.rb`.

### Computer controller API (`controllers/docs/computer.md`)
- Flow: discover roots (`GET /accessibility/roots`, `/accessibility/windows`), then either
  `GET /screenshot/` (visual) or `POST /accessibility/snapshot` (semantic, retained). Keep the returned
  **`state_id`**, and keep refs with the snapshot that produced them and coordinates with the
  screenshot that produced them.
- Progressive reads on a retained snapshot: `/accessibility/search` (query plus role/state filters;
  limit 20, max 200), `/accessibility/expand` (ref, depth 1, `max_nodes` 100/200), `/accessibility/inspect`
  (requested fields), `/accessibility/read-text` (offset and length, 4 KB default, 64 KB max).
- **`POST /actions` is a transaction** of actions with targets (`{"ref": …}` or
  `{"point": {"space": "capture_px" | "desktop_px", "x", "y"}}`). It returns execution and cleanup
  facts plus a **successor `state_id`**; the docs say to search again in the successor rather than
  reuse a predecessor's ref. Coordinates name their space explicitly, so a point from a scaled
  screenshot can't be mistaken for desktop pixels. Worth adopting in `wrangle vnc` (Retina 2x guests!).
- Bearer-token auth from a token file; artifacts (screenshots) fetched by id.

### Visual adapter: X11 only
`linux-visual-adapter.md`: capture through Pillow/XCB and input through XTest. **A declared Wayland
session fails closed**, even with XWayland's `DISPLAY` set. So on Omarchy/Hyprland NOCA would have
semantics but no screenshots or coordinate input. wrangle's VNC surface (QEMU framebuffer, RFB input)
fills exactly that gap without installing anything in the guest.

### OSWorld setup (`.github/workflows/osworld-weekly.yml`, `.github/scripts/osworld_report/`)
- Self-hosted runner on an EC2 host; an AWS role launches per-task VMs. OSWorld 1.0 runs every Sunday
  (360 tasks, about 7 h); OSWorld 2.1 every other Monday (108 tasks, about 11 h). Smoke runs (2–3 tasks)
  are triggered by commit-message markers (`[osworld-smoke]`, `[osworld-2.1-full]`, …).
- Each run streams finished tasks to S3. A report script then writes a task-by-task comparison with
  the previous full run, plus an **LLM failure analysis** of every task under 1.0 (categories: agent
  error, grader issue, task ambiguity, simulated user, environment, step budget). About 145k tokens and
  under 2 minutes per failed task.
- Traces are published as a Hugging Face dataset (access restricted).
- For wrangle: OSWorld's task VMs are Ubuntu desktops. Our path would be an OSWorld task image under
  QEMU on coop (`~/vms/vm`), driven through the VNC surface and, once it exists, AT-SPI. Borrow the
  report idea for `bench/`: a per-task diff against the last run plus an automatic failure category.

### Credential separation ("passwords never enter the sandbox")
Provider API keys stay on the host: the CLI's router injects them into model requests, and the agent
sandbox only gets its own service token on tmpfs. Secrets are stored as references (Secret Service,
systemd-creds or a vault), never as values in arguments, logs or configs. VM desktop passwords live
in the same referenced bundle per VM. wrangle already does the equivalent (fnox and Keychain on the
host, ⟦secret⟧ placeholders, `copy-secret`); keep model keys out of any guest-side process.

### Concrete borrow list
1. *(first version built: `wrangle atspi`)* AT-SPI provider for Omarchy (reads **and** native actions, not a reader only), run over ssh in the
   session environment: budgets plus explicit frontiers, opaque refs, 8 retained looks,
   protected-role redaction, native actions only. Limits: [the probe](#at-spi-probe-on-omarchy-2026-12-21).
2. Explicit coordinate spaces (`capture_px` vs `desktop_px`) in `wrangle vnc` and the vnc tool.
3. Successor state ids returned by every action (wrangle's act already returns a fresh list; make the
   id explicit).
4. A desktop discovery budget for macOS AX (1 s total, 50 ms per process).
5. Bench reports with a per-task diff and an LLM failure category; an OSWorld smoke set on coop.

## AT-SPI probe on Omarchy (2026-12-21)

Eric's hands-on findings, then one small fixture per toolkit (a button that counts, a field) run in the
Omarchy VM (Hyprland, Wayland). A press counts as working only when the counter moved:

| | GTK4 4.22 | GTK3 3.24 | Qt 6.11 | Chromium 151 | Electron 43 |
|---|---|---|---|---|---|
| Read the tree | yes | yes | yes | yes | yes |
| Press (Action) | yes | yes | yes | yes | yes |
| Set text (EditableText) | yes | yes | yes | **no** | **no** |
| Focus a field (`grab_focus`) | **no, returns an error** | yes | yes | yes | yes |
| Focus it, then type over VNC | no | yes | yes | yes | yes |
| Window position + AT-SPI window coordinates → VNC click lands | yes | yes | yes | yes | yes |
| Press on a hidden workspace | yes | yes | yes | yes, see below | yes |
| Registers with accessibility off | yes | yes | no | no | no |

The clicks were tried tiled and floating (Electron on both X11 and Wayland) and all landed.

**Setup.** Setting `org.a11y.Status IsEnabled` on the session bus makes running Qt apps register, with no
restart. Chromium and Electron always need `--force-renderer-accessibility` (without it only the
window frame shows), plus either `IsEnabled` already on at launch or `ACCESSIBILITY_ENABLED=1`.

**Coordinates.** Screen coordinates are wrong: GTK4 reports 0,0 for everything, and the other Wayland
apps repeat the window-relative ones. Only an X11 (XWayland) window reports real ones. Window-relative
coordinates are right, so `hyprctl clients` position + window-relative centre is a real screen point.

**AT-SPI's synthetic key and mouse input reports success and does nothing** (Eric).

**Chromium on a hidden workspace freezes its tree.** It catches up only when asked for something, and
then to the moment *before* that request: after press 2 the tree shows the result of press 1. A
read-back would credit every press with the previous one's effect. A hit test on the page
(`get_accessible_at_point`) changes nothing and brings the tree up to date, so it goes before each read.

**GTK4 check boxes expose no action**, and GTK4 calls a password field plain `text` (its text reads as
bullets).

**Drop-downs, per toolkit** (added after the 0.8.0 probe):
- **Calc:** combo items are `table cell`s in a separate popup window with actions `expand or contract`,
  `edit` and `activate`. Picking needs `edit` (select and focus) then `activate` (commit); the combo
  exposes no value, so read-back reopens the combo and checks the item's `selected` state.
- **GTK3:** items are `menu item`s under the combo with a `click` action; the combo's Selection interface
  names the chosen item.
- **Qt 6:** the combo has no press action and its items appear as `menu item`s in a separate dialog when
  opened (open it with a VNC click); `Press` on the item works and the combo's child `text` reads the value.
- **Chromium and Electron:** items are `menu item`s under the combo with a `select` action; the chosen
  item's `selected` state reads back.
- **GTK4:** `Gtk.DropDown` list items expose no press action (only `listitem.scroll-to`), so picking still
  needs a VNC click at the item's point.

**LibreOffice** exposes its dialogs, toolbars and cells (name, text and bounds), but a Calc sheet
claims 2,147,483,647 children and its cells offer neither an action nor editable text. Read the
visible cells only; enter values over VNC. Calc recreates selected cells with new paths on every read,
so `tree_changes` pairs gone/new records with the same fingerprint and place to avoid false proof.

What this means for the design:

- **Semantic actions go through AT-SPI, raw input never does.** Don't offer its synthetic input at
  all: a false success is worse than an error. Keys and pointer stay on VNC (or CDP in Chromium).
- **Check every action by reading the state back**, not by the call's return value.
- **An AT-SPI element can be clicked over VNC**, for controls with no action (Calc cells, Nautilus
  files), by adding the `hyprctl` window position. Only while its workspace is showing.
- **Text in Chromium and Electron:** focus the field through AT-SPI, confirm the `focused` state, then
  type over VNC. Never type without that check: with GTK4 the focus call failed, so the text went to
  the button that had focus and its space pressed it.
- **Hidden workspaces are the gain over VNC**, which only reaches what is on screen.

## Observe: OCR plus an icon detector (evaluation, 2026-12-21)

Evaluated on Apple Silicon against the Omarchy VM and macOS Tart screenshots
(`/Users/ericboehs/tmp/omniparser`, report in `REPORT.md`):

| Approach | Warm time | Peak RSS | Finds |
|---|---:|---:|---|
| Apple Vision OCR only | 0.60–0.67 s | Swift process only | Best line-level text; merges the macOS menu bar into one line; no Dock, tray, toolbar or traffic-light targets |
| Full OmniParser v2 (icon_detect_v3 + EasyOCR + Florence-2 captions) | 2–9 s typical, 21 s outlier; 11 s cold | ~2.5 GB MPS, ~19.7 GB CPU | All targets and menu items, but icon captions are not click-by-name reliable (`Safari` → "A thermometer…") and 2–7 large false-positive boxes appear |
| Detector + Vision hybrid | 0.92–1.05 s (Vision ~0.65 s + detector ~0.33 s; 1.8 s cold incl. 1.0 s load) | ~1.34 GB | Dock 24/24, tray, Chromium toolbar, window buttons at 1280; Vision's text accuracy retained. Vision's line boxes swallowed per-item menu-bar and traffic-light boxes until the merge rule was changed |

The shipped design is the **hybrid**: `wrangle vnc observe` keeps Vision in Swift and calls an
optional external detector command (`$WRANGLE_VNC_DETECTOR`) with a 10 s timeout and Vision-only
fallback. The merge rule splits any OCR line overlapping two or more detector boxes into one ref
per box (labelled with the words whose centres fall inside, else `[icon]`), keeps other lines and
drops boxes they fully contain, and emits leftover boxes as `[icon]` refs. `vnc/detector/detect.py`
runs `icon_detect_v3` at `imgsz 1280` (at 640 it misses traffic lights and small toolbar icons);
weights are downloaded separately, never vendored.

**Licences:** `icon_detect_v3` weights (YOLOv9-E TorchScript) are MIT, as is `icon_caption`
(Florence-2, not used here). The older `icon_detect` weights and the `ultralytics` package are
AGPL-3.0 and are deliberately avoided; OmniParser's Python code is CC-BY-4.0 (attribution kept in
`detect.py`). Apple Vision is an on-device framework with no download.

**Decision:** ship the detector + Vision hybrid as an opt-in external command, not full
OmniParser; Vision-only stays the default. This keeps the Swift binary Python-free, observe fast
(~1 s detector+Vision warm plus process/model load per call), and the text accurate while making
Dock/tray/toolbar/menu-bar/window-button targets clickable by ref.

## A five-minute deterministic bench from OSWorld (pilot, 2026-12-21)

The Password Game varies too much to compare changes: rules, CAPTCHAs and puzzles are random, and runs
of one build ended anywhere from rule 14 to 20. OSWorld 1.0 (Apache-2.0) has what is missing: a fixed
start file, a one-line instruction and a checker that compares the saved file with a reference.
NOCA runs all 360 tasks (about 7 h) or a 2 to 3 task smoke test, on AWS VMs. Neither its VMs nor
OSWorld's runner is needed here: the task files and OSWorld's own checkers are.

**What was checked**

- Of OSWorld's 117 LibreOffice tasks, 85 score 0 on the untouched file and 1 on the reference with its
  checkers running on this Mac.
- 17 of those were opened and saved by the Omarchy VM's LibreOffice 26.2 with no agent. 14 still scored
  0 and 1; three Impress references did not survive the re-save (73c99fb9, 9cf05d24, 08aced46).
- Setup is about 4 s a task (new LibreOffice profile, new file, one window alone on a workspace),
  saving over UNO and grading about 1 s. No network, dates or logins.

**Pilot**, `vnc` tool only, DeepSeek V4.1 Flash 1214 Fast, 120 s limit, two runs each:

| Task | App | Passed | Agent time | Calls |
|---|---|---|---|---|
| 51b11269 sort by amount | Calc | 2/2 | 43, 43 s | 15, 15 |
| 1e8df695 add a Profit column | Calc | 2/2 | 35, 53 s | 14, 17 |
| 1273e544 copy a column to a new sheet | Calc | 2/2 | 42, 47 s | 14, 16 |
| 0b17a146 subscript the 2 in H2O | Writer | 1/2 | 58, 36 s | 16, 12 |
| 72b810ef strike through the last paragraph | Writer | 2/2 | 39, 41 s | 14, 14 |
| edb61b14 font on the last slide | Impress | 2/2 | 38, 45 s | 11, 14 |
| *spare:* 1334ca3e zoom out | Calc | 2/2 | 18, 48 s | 6, 16 |
| *spare:* e528b65e capitalize each word | Writer | 2/2 | 35, 35 s | 12, 13 |
| *spare:* 0810415c double line spacing | Writer | 2/2 | 58, 56 s | 20, 19 |
| *spare:* 4188d3a4 freeze A1:B1 | Calc | 1/2 | 72, 120 s (limit) | 19, 31 |

The first six make the short set: about 4.8 minutes one after another. The one miss was real (the dash
was subscripted, and the agent said it was done).

Left out: 66399b0d (table "at the cursor", which this LibreOffice opens elsewhere) and 39be0d19 (a
correct table in a position the checker does not accept).

**Limits.** The start and the score are deterministic; the agent is not. With 11 of 12 passes, the short
set is close to its ceiling: it catches breakage, and time and calls show improvements, but a better
pass rate needs harder tasks (the rest of the 85, nightly). From NOCA, take the per-task comparison
with the last run.

### Built, and first measurements (2026-12-21)

This is now `bench/run.rb --suite quick`. The subscript task was replaced by the double line spacing one
(0810415c): its document has eight H2Os, the reference changes all of them, and the checker passes a
run that changes one, so the thorough agent ran out of time and the lazy one passed.

Three setups, three runs each, alternating, same model and limit:

| | Passed | Agent time per run | Calls per run | Cost per run |
|---|---|---|---|---|
| A. `vnc` alone | 18/18 | 313, 297, 223 s | 107, 100, 87 | $0.16 |
| B. `vnc` + `atspi` | 18/18 | 275, 267, 211 s | 99, 99, 79 | $0.15 |
| C. `vnc` + select-all warning | 17/18 | 330, 369, 245 s | 107, 118, 84 | $0.18 |

- **B is about 10% faster**, in all three rounds. The clear gain is the strike-through (13 to 23 s against
  29 to 38 s): one closed-menu press replaces finding a toolbar icon. The other tasks overlap. The agent
  still looks with both tools (64 `atspi` and 32 `vnc` observes), so it pays for much of the screen twice.
- **C did not help and is not merged.** Every select-all here was legitimate (a font box, a cell
  reference), and the agent's reasoning never mentioned the warning. Its seven warned tasks took 138 s
  longer in total than A's average, the other eleven 27 s less; harder attempts also use select-all more,
  so that is no proof of harm. The failure had no warning in it (it copied A1:A19 and missed row 20). The
  case for the warning is the Password Game, where it is still to be tested.
- **Everything sped up over the hour** (A: 313 to 223 s), which is why setups must alternate.
