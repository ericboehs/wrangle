# Changelog

## [Unreleased]

- `wrangle vnc session start|stop|status`: a persistent VNC session. `start` launches a detached
  daemon (log `$WRANGLE_HOME/vnc/session-<id>.log`) holding one RFB connection and listening on a
  mode-600 Unix socket `$WRANGLE_HOME/vnc/session-<id>.sock` (mode-700 directory, id = short hash
  of endpoint + username); it exits after `WRANGLE_VNC_SESSION_IDLE` seconds idle (default 600) or
  on `stop`, removing the socket. One-line JSON protocol: request `{"args":[...],"cwd":"...",
  "env":{only WRANGLE_VNC_* keys except the password}}`, reply `{"stdout":"...","stderr":"...",
  "exit":N}`; requests are serialized. The daemon runs the existing command handlers (refactored
  to take an already-open client and captured output) against its live connection, keeps a
  continuous update reader so the framebuffer stays fresh (requesting an update before each
  command), applies the input delay once after connecting, and on a dropped connection reconnects
  once (with the session gap and input delay again) and retries only if no input was sent. The CLI forwards commands to a live session socket and prints its
  stdout/stderr/exit code, falls back to running directly when there is none, removes a stale
  socket, and `WRANGLE_VNC_SESSION=0` disables forwarding. The pi `vnc` tool starts a session
  automatically on the first call unless `WRANGLE_VNC_SESSION=0` (never exposing the endpoint or
  password to the model). Swift tests cover protocol encode/decode, socket path/id, the idle timer
  and the stale-socket check; Node tests cover session start on first call and disabling. TCP
  receive now polls in short slices so cancelling an update reader unblocks cleanly.

- `wrangle vnc ground --escalate auto`: the first point is accepted without escalating only when it
  lands on a TEXT ref whose text matches the description (`RefResolver.textMatches` /
  `checkEscalation` in VNCCore, pure and unit-tested). Matching is case-insensitive with
  punctuation normalized; it matches when the trimmed ref text (2+ chars) is contained in the
  description, any 3+ letter word of the ref (minus stopwords like `the`, `and`, `button`, `icon`,
  `menu`) appears as a word in the description, or a quoted string in the description matches the
  ref text. Auto now escalates when the point lands on an `[icon]` ref (unverifiable), on no ref,
  or on non-matching text, printing the reason (e.g. `holo4-35b escalated: holo-3.1-4b point hit
  [icon] box (unverifiable)` or `... point hit text 'Wi-Fi' not in the description`) and the
  acceptance (`holo-3.1-4b: point hit text ref 12 'Focus' matching the description`). Without an
  escalation endpoint the behavior is unchanged. Updated the pi `vnc` tool guidelines, README and
  docs. Ground ends with an `answer: click ref N (or x,y X,Y)` line naming only the final point's
  ref (an agent clicked the rejected first-model ref when the reason named it).
- `wrangle vnc` input commands (`click`, `type`, `key`, `scroll`, `drag`) accept `--observe`: after
  the input and the existing settle/quiet-screen wait, the post-action frame is OCR'd (plus the
  optional detector) in the same session with the same code `observe` uses, printing exactly what
  `observe` prints, saving the observe state for `--ref`, and writing the annotated PNG to
  `--shot`. The pi `vnc` tool uses `--observe` for input actions instead of a second
  `wrangle vnc observe` call, so a click/key pays one connection instead of two.

- `wrangle vnc ground`: width override `WRANGLE_VNC_GROUNDER_WIDTH` (integer 320–4096, default
  `Grounder.defaultWidth` = 1280, never upscaled past the native framebuffer width), printed in the
  point/timing line as `width N`. The escalation model gets its own width,
  `WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH` (default 1600): a 59-target sweep found Holo4-35B-A3B at
  94.9% with 1600 px vs 86.4% at 1280, while Holo3.1-4B tied at 1280 and 1600 (so 1280 stays). Ground now runs the same Vision OCR + optional detector ref
  building as `observe` on the same framebuffer and checks whether the first point falls inside a
  ref box (text or icon) with 1% of the width tolerance (`RefResolver.hit`, pure and unit-tested
  in VNCCore). If it hits nothing and `WRANGLE_VNC_GROUNDER_ESCALATE` is set, it asks that second
  OpenAI-compatible endpoint (model `WRANGLE_VNC_GROUNDER_ESCALATE_MODEL`, default
  `mlx-community/Holo4-35B-A3B-4bit`, optional `WRANGLE_VNC_GROUNDER_ESCALATE_KEY`) with the same
  image and prompt and uses its point. New `--escalate auto|always|never` (default auto); the point
  line names the answering model and reason (e.g. `holo4-35b escalated: holo-3.1-4b point hit no
  ref`). Ground prints the ref the final point landed on (number and text or `[icon]`) when there
  is one and saves refs to the observe state so `click --ref` works afterwards; `--shot` and
  `--click` use the final point. With no detector configured, icons often have no ref, so auto
  escalates more often. `vnc/grounder/README.md` now documents both servers (4B on port 8090,
  35B on 8091; ~4.4 GB + ~21.7 GB memory) and that moving to an M5 Ultra is just changing the
  URLs.

- pi `vnc` tool: `ground` takes an optional `escalate` (`auto|always|never`) passed through as
  `--escalate`; the escalation env (`WRANGLE_VNC_GROUNDER_ESCALATE*`, `WRANGLE_VNC_GROUNDER_WIDTH`)
  is inherited by the child and never shown to the model. Guidelines mention auto escalation and
  that ground saves refs and prints the ref it landed on. Added Node tests.

- `wrangle vnc ground DESCRIPTION [--shot OUT.png] [--click]`: asks a local GUI-grounding vision
  model (Holo3.1-4B via an OpenAI-compatible `/chat/completions` endpoint) where an icon or
  control is. Grabs the framebuffer, resizes to 1280 px wide, sends a JPEG data URL with the Holo
  prompt (temperature 0, `max_tokens` 32, thinking off, 30 s timeout), parses the 0–1000 point
  robustly in VNCCore (rejecting outside 0–1000), maps it to framebuffer pixels, and prints
  `point X,Y  (model 512,230 of 1000; 0.71 s)`. `--shot` writes a dotted close-up crop (about 25%
  of the width); `--click` clicks it with the `click` input path and Apple-session delay. Config
  only from `WRANGLE_VNC_GROUNDER` (required base URL), `WRANGLE_VNC_GROUNDER_MODEL` (default
  `mlx-community/Holo-3.1-4B-4bit`) and optional `WRANGLE_VNC_GROUNDER_KEY`; exit 4 with the
  model's text when no point parses. Ships `vnc/grounder/README.md` and `vnc/grounder/serve.sh`
  (mlx-vlm server, SSH tunnel, moving to another Mac by changing the endpoint).

- pi `vnc` tool: `ground` action (description required) returning the point and the close-up
  image, offered only when `WRANGLE_VNC_GROUNDER` is set (otherwise refused with how to set it);
  guidelines say to use ground for icons and controls with no OCR text, check the close-up before
  clicking, then click the reported x/y. The model never sees the URL or key.

- `wrangle vnc observe` icon detector: `vnc/detector/detect.py` now runs as a resident Unix-socket
  server (`$WRANGLE_HOME/vnc/detector.sock`, directory 700, socket 600). Client mode imports only
  the standard library, starts `detect.py --serve` detached (log at `$WRANGLE_HOME/vnc/detector.log`)
  when needed, replaces a stale socket or a server loaded with different weights, and falls back
  in-process if the server fails. Serve mode loads torch and `icon_detect_v3` once, answers one
  request at a time, exits after `$WRANGLE_VNC_DETECTOR_IDLE` (default 900 s), and removes its
  socket. Swift runs Vision OCR and the detector concurrently (writing the PNG on a background
  thread) and `WRANGLE_VNC_TIMING=1` prints the frame/Vision/PNG/detector/merge breakdown. Detector
  boxes with no OCR text inside that cover more than 8% of the screen are dropped as noise
  (configurable in `HybridMerge`). Added Python client/server tests (`bundle exec rake
  detector_test`, fake model without torch) and Swift filter tests.

- `wrangle vnc --username NAME` (or `WRANGLE_VNC_USERNAME`) drives a macOS guest's Screen Sharing:
  the password file holds that account's password, the login uses Apple DH (RFB security 30), and a
  server offering no authentication is refused. macOS drops input in a session's first 2–3 s, so
  Apple-session input waits until the session is 3 s old (`WRANGLE_VNC_INPUT_DELAY` overrides).
  Screenshots after input apply incremental updates until the screen is quiet, chords press with
  short gaps, sessions keep a 1.5 s gap after the previous one ended, a command that fails that way
  before any input is retried once, and server names decode as UTF-8.

- pi `vnc` tool: reads optional `WRANGLE_VNC_USERNAME` and passes `--username` after
  `--password-file` without showing it to the model; its guidelines cover macOS guests (Command
  shortcuts, the 3 s input delay, and 3200x2000 Retina screens where observe refs beat guessed
  coordinates).

- `wrangle vnc observe`: optional external icon detector via `$WRANGLE_VNC_DETECTOR` (command
  gets a mode-600 temp PNG, 10 s timeout, JSON `[{"bbox":[x,y,w,h],"score":float}]`); failures
  print one note and fall back to Vision-only, and unset leaves Vision-only unchanged. Vision
  lines overlapping two or more detector boxes split into per-box refs labelled with the words
  inside them or `[icon]`; leftover detector boxes become `[icon]` refs. Refs carry a kind
  (`text` or `icon`) in the printed list and state, still in reading order with `--ref` working
  for both. Ships `vnc/detector/detect.py` (OmniParser's MIT `icon_detect_v3`, imgsz 1280) and
  `vnc/detector/README.md` (uv venv setup, MIT weight download, no vendored weights).

- `wrangle vnc observe [--match RE] [--min-confidence F] [--shot OUT.png]`: OCR the remote
  framebuffer with Vision into reading-order numbered refs, save them atomically (mode 600) under
  `$WRANGLE_HOME/vnc/` keyed by endpoint, and optionally write an annotated PNG. `click --ref N`,
  `move --ref N`, `scroll --ref N` and `drag --from-ref A --to-ref B` act on the centre of a ref;
  missing or stale state (out-of-range ref, changed framebuffer size) refuses with "observe again"
  and exits 3. New pi `vnc` tool (`extensions/vnc.ts`, pure logic in `extensions/lib/vnc.ts`) for
  observe, screenshot, click, type, key, scroll and drag over a remote VM, configured by
  `WRANGLE_VNC` and `WRANGLE_VNC_PASSWORD_FILE`; each input action returns the fresh refs and a
  screenshot.

- `wrangle vnc`: a headless RFB/VNC surface for any VM. `wrangle-vnc` (built and cached by
  `lib/wrangle/vnc_tool.rb`) takes screenshots from the framebuffer and sends input as RFB pointer
  and key events, with VNC password authentication (type 2) for QEMU and Tart servers. Commands:
  `info`, `screenshot`, `click`, `move`, `drag`, `scroll`, `type`, `key`; see the README's "VNC
  surface".

- safari tool: `WRANGLE_CDP=host:port` (or a Unix socket) points every session at a Chromium over
  the DevTools protocol, for example the bench Chromium in a Linux VM, instead of the Mac's Safari.
  Window placement and auto-layout are skipped there, and `windows`, `attach` and `place` refuse so
  an agent never reaches the host's Safari. Plan for a fuller Linux driver: docs/plans/linux-driver.md.

- Tool habit: check anything that needs regular upkeep (a timer, a pet that must be fed, a draining
  meter) every few actions, not only when the page complains.
- Bench `--learn`: the notes are a growing history; each attempt writes only its new notes, added
  under an "Attempt N" heading, so the 2000-character limit no longer forces condensing.

- Bench: the rule timer, the panel and assisted-rule attribution count "Rule N" only from the game's
  own session, so a lookup page naming later rules no longer moves them (learning run 3 reported
  "assisted at rule 32" while on rule 24).

- Tool habit: after an edit, check the result with `text` (or the act reply) before taking a
  screenshot, and screenshot only for what is visual.
- Desktop SET_TEXT accepts line breaks and tabs (a multi-line note); other control characters are
  still refused, and the overlay caption flattens them so they cannot start an overlay command.
- Bench: Password Game scoring falls back to the game's window before closing the runner's session
  (closing it closed the window the fallback needed) and logs why the session was unreadable.
- `wrangle color` and the Safari tool's `color` action read hex colors locally: computed CSS and
  masked screenshot pixels for a ref, or just pixels for a window region.

- Tool habit: after about five failed tries at one requirement, stop guessing and look up the
  general idea behind it.
- Bench `--assisted` (implied by `--learn`): after five tries or three minutes on one rule the agent
  may look that rule up, the game included, and results say "assisted at rule N" (from its game
  lookups and its own `ASSISTED:` line). Fair-play runs are unchanged.

- Safari scrolls half a screen by default. Choose 0.1–5 screens with `act --amount N`
  or `amount` in a `steps` item.

- Safari `steps` can capture up to eight masked control close-ups or window shots after acts
  and return them as a single labelled contact sheet.
- VM stepper benchmarks accept `--learn N` to carry TextEdit notes across attempts, show the
  attempt on the live panel, and report the best result alongside each attempt's notes and optional video.

## [0.6.0] - 2026-12-20

- Safari `steps --batch` and the safari tool run up to 32 acts from one observation, following
  controls across numbering changes and reporting where a batch stopped.
- Safari acts retry once after document replacement if the same control is still available.
- The safari tool lays windows out by itself: a page opened full width moves to the left half when
  a second window opens on the right, and takes the full width back when that window closes. The
  bench opens the task page full width.
- The scroll indicator is three chevrons beside the pointer, travelling the way the page scrolls.
- Added a browser-free `youtube` tool for pi and the benchmark stepper: search, video details, timestamped transcripts and labeled frame grabs.
- Safari and local desktop sessions now show a blue agent pointer by default across displays.
  Click ripples follow the glide without delaying actions or moving your cursor. Set
  `WRANGLE_SHOW_POINTER=0` to disable it or `WRANGLE_POINTER_WAIT=1` to wait for each glide.
  The overlay starts in the background and exits after 15 idle minutes by default.
- Safari scrolls smoothly with the pointer enabled and waits for scrolling to settle.
- Bench: the Password Game has a seven-minute limit per rule and runs up to 40 minutes, so the rule
  limit decides when a run ends.
- `WRANGLE_DRAG=1` enables real mouse drags on cross-origin frames and canvases with `act REF --direction left|right|up|down`. VM benchmarks opt in.

## [0.5.0] - 2026-12-20

- Secrets on screen: API keys, tokens and private keys reach the caller only as
  `⟦secret N · chars · sha⟧` placeholders in every Safari and desktop reply, in what deciders and
  planners are sent, and in the audit log; screenshots are masked from the DOM and by text
  recognition. `wrangle copy-secret N` (the tools' `copy_secret`) copies the value to the clipboard,
  concealed and cleared after 60s, and returns only a receipt.
- Actions happen in plain sight: before each action, Wrangle raises the window it acts on and
  brings its app to the front (Safari through the bridge, native apps through Accessibility), each
  only when it is not there already. Reads leave the screen alone. `WRANGLE_RAISE=0` turns it off.
- Window placement: `wrangle place --side left|right|full [--display N]` (the safari tool's `place`
  action, plus `side` on `open`) moves a window the session opened; a handed-over window or a lookup
  tab is refused. `--side full` joins left, right, top and bottom.
- Close-ups: `wrangle screenshot --ref N` or `--region L,T,W,H` (fractions of the window) returns a
  sharp crop enlarged to 1200 px, so an agent can read fine print or a picture without changing
  Safari's zoom.
- Tool habits: the task page on the left and each lookup in its own window on the right, closed as
  soon as it answers; close sub-task sessions straight away; never change browser settings to read
  something; never drive Safari through the desktop tool.
- Bench: the stepper opens on display 0 in the VM; the Password Game goal keeps the game left and
  lookups right; scoring falls back to the window showing the game when the session name was lost;
  each run quits the Clock app left by the last one; recordings keep the halves instead of a full
  window.
- Bench: a staged task's `rule_limit` (the Password Game: five minutes) ends the run when one rule
  outlasts it, scored where it stopped, and the panel shows the rule's time against it; Safari
  restarts between runs, since it keeps a site's page zoom in memory while it runs.

## [0.4.1] - 2026-12-20

- Lookup tabs: `wrangle open URL --tab-of SESSION` (the safari tool's `tab_of`) opens a tab in the
  window another Wrangle session opened, and closing it closes only that tab, after proving the tab
  still holds its document. The window's own session keeps working while every extra tab is
  Wrangle's (tab sessions register in `~/.wrangle/tabs`) and brings its tab to the front when it
  acts; an unaccounted tab still means the user reclaimed the window, and the session stops.
- A fill is no longer refused as stale because its own field's text changed (an editor that
  reformats, a page that keeps rewriting it); the same element, its role, read-only and disabled
  state, the document and every other field still count.
- The safari and desktop tools teach general habits: handle time-critical changes first and in few
  calls, look facts up in a lookup tab instead of guessing and close it after, stop when the task
  can no longer progress, and format a run of text in one selection. With
  `WRANGLE_SAFARI_PLACEMENT=full` the safari tool fills the screen instead of half of it.
- Overlay: typed text shows in captions again (secret fields show a count), an optional drawn arrow
  (`WRANGLE_OVERLAY_CURSOR=1`) for VM recordings, a `scroll up|down` badge, and a `hud` panel.
- Bench: recorded VM stepper runs show a live panel (model, rule, time, tool calls, lookups, what the
  agent is doing) and start with stray Safari windows closed. The `password-game` task asks for fair
  play (only rules shown so far, no lookups of the game, one answer per guess) and stops at game over;
  `bench/password_game.rb` (a game-specific harness for comparison) gains `--record`,
  `--until-rule`, an on-screen stats panel and a Google lookup for the YouTube rule. The recorder
  leaves out the system cursor when the overlay draws one.

## [0.4.0] - 2026-12-20

- Desktop stepping for agents: `wrangle act REF` steps one observed action and looks again, with
  numbered screenshots and a `text` op. Batch act (`wrangle steps --batch JSON --approve-op
  OP[:pattern]`, the desktop tool's `steps`) runs a whole visible sequence in one call. It matches
  each step by role and label, and stops at the first step that does not match, or before a
  consequential or KEY step that follows an unverified one. A Finder rename takes about 4s.
- Click mode (`WRANGLE_CLICK=1`) adds OPEN, SELECT, KEY_RETURN and KEY_ESCAPE. OPEN is consequential
  unless the item is a plain folder. Approve rules are anchored, case-insensitive `OP:pattern`
  matches, and typed text with control characters is refused (in Ruby and in the helper).
- A snapshot from an explicit observe is reused for up to 1.5s (`WRANGLE_FRESH_REUSE_MS`) for
  non-consequential acts, never right after a dispatch. The click hit-test runs again after the
  pointer glide, so a popup that appeared meanwhile is not clicked.
- The pointer overlay's FIFO lives in the per-user temp directory. It is opened with `O_NOFOLLOW`,
  written only when it is a FIFO owned by this user, and shows only a character count, not the
  typed text.
- Deciders: Jev, OpenAI and Apple (on-device), with `--vision` showing the decider a numbered
  screenshot. The hybrid planner (`wrangle task --planner openai:MODEL[:effort[:fast]]`) splits a
  goal into legs, predicts steps for the fast decider, and rescues it when it stalls. `:fast` uses
  OpenAI's priority tier.
- Skills replay only for the exact same goal. `--allow OP[:pattern]` grants pre-approval for one
  task. Taught skills keep verified actions, keys and navigation, and drop real retries and inverse
  pairs (compared by full target identity).
- Bound approval (#5): a consequential task action is parked in a live session bound to its proposal,
  scope and revision. `wrangle approve` delivers it exactly once and `wrangle decline` spends it
  without sending anything. The parked socket accepts nothing else, and every parked approval is
  summarized.
- Safari `act REF --select-range START:END` selects text in an input, textarea or contenteditable
  (code-point offsets) and fires `selectionchange` so editors sync. The reply reports the selected
  text, or only its length for passwords. `open` accepts only http(s) and `about:blank`.
- Session servers exit once their socket file is deleted or taken over. `open` stops waiting as soon
  as a server dies while starting. The bridge finds Safari through the process table when
  LaunchServices loses it, and closes a window that a failed `open` created.
- `agents/wrangler.md`: the recommended way for an agent to use Wrangle is to plan and hand GUI work
  to a fast wrangler subagent. It runs Baseten DeepSeek V4.1 Flash 1214-Fast, falls back to
  opencode-go and Fireworks, and takes a consequential action only with the user's stated approval.
  On 11 desktop tasks it scored 21/22 over two runs, with a 6.1s median (the built-in planner: 11/11
  at 11.2s).
- `bench/`: a stepping benchmark over Safari and macOS tasks, Tart VM routing with a host-side
  OpenAI relay (no key enters the VM), recordings, clean VM resets, a game-only Password Game runner,
  and `MODEL:fast` for openai-codex runs.
- CI tests Ruby 3.2, 3.4 and 4.0. The coverage floor is 90% of lines and 85% of branches
  (`COVERAGE_BRANCH_FLOOR`).

- Observations reach into open shadow roots and same-origin frames, with geometry and hit-testing
  mapped to the top viewport. Cross-origin frames are counted (`frames_skipped`) rather than
  silently missing.
- New observed action kinds: `key` (Enter in a single-line field, arrows in an open combobox, Escape
  when a dialog or menu is open), `hover` (controls that declare `aria-haspopup`), and `dialog`
  (allow the next confirm with one exact message). The model can only choose one that was offered;
  none of them are offered to Jev.
- Page dialogs never block the bridge: alerts are noted, confirms answer Cancel unless allowed, and
  prompts answer null. Each is reported once in `observe`/`act` output, and a lent tab gets its own
  dialogs back when the session closes.
- `fill` on a contenteditable goes through `execCommand("insertText")`, so rich editors keep the text.
- A window Wrangle opened follows `target=_blank` links in place instead of losing scope to a new tab.
- `wrangle text` reads the whole page, paged with `--offset`/`--limit`; `--match` searches all of
  it, and `--context N` brings N lines around each match the way `grep -C` does; `--viewport` keeps
  the old on-screen behaviour.
- `wrangle screenshot [--output PATH]` saves a PNG of the scoped window (`screencapture -l` for Apple
  Events, Safari's own tool for `--backend mcp`, `Page.captureScreenshot` for CDP).
- `extensions/safari.ts`: a pi `safari` tool (open/attach/observe/act/text/screenshot/close) that
  wraps the CLI, returns screenshots as images, and parks new windows on the second monitor.

- `--backend cdp --cdp ENDPOINT` (or `WRANGLE_CDP`) drives an isolated Chromium over the Chrome
  DevTools Protocol: `windows --titles` lists page targets, `attach` takes one over by target id,
  `open` creates one this session owns, and `observe`/`act`/`text`/`run` work unchanged because the
  page JavaScript, the request JSON, and the document epoch are the same. `ENDPOINT` is a Unix
  socket or `host:port`. Placement flags and `displays` are refused: a page target has no geometry.
- The CDP bridge is Ruby's standard library only — a small HTTP client, an RFC 6455 WebSocket client
  (masked frames, fragmentation, ping/pong, a 32 MiB message cap), and the same rules the MCP bridge
  keeps: reinstall the runtime for a read, never re-dispatch a mutation, and close only a target the
  session opened. A target that vanished, or an attached one whose page changed, is a lost scope.
- The CDP endpoint is not trusted: response heads, chunked bodies, WebSocket frames, and messages are
  all capped, connects and writes end at the request deadline, a server frame that is masked or sets
  a reserved bit is refused, and a connection left half-read by a timeout is never reused.
- Handing the keyboard back after `open` can no longer fail the open: a nil, vanished, or refusing
  app is ignored, and a JXA nil (which is truthy) is no longer mistaken for an app (#6).

## [0.3.0] - 2026-10-02

- UI skills: `wrangle run` and `wrangle task` apply a matching procedure from
  `~/.config/wrangle/skills`. Jev may choose only an indexed skill id or `none`. `--teach` saves a
  thin skill after success. A skill is a plan of sub-goals, not authority over live page state.

## [0.2.0] - 2026-09-30

- Native macOS desktop engine: `wrangle task --app APP --goal GOAL` runs a bounded
  observe → decide → preview → execute → verify loop in one exact application window (Jev by
  default, at most 8 actions), and `attach`/`observe`/`drill`/`preview`/`execute`/`continue`
  drive the same loop interactively through a persistent session server.
- One exact window, never more: the CoreGraphics window and process birth-time identity are
  re-verified before every snapshot and dispatch. A replaced process, moved window, or ambiguous
  target fails closed instead of acting. Policy denies credential handoffs and window-control
  actions outright; consequential actions need a separate `--approve` approval.
- At-most-once dispatch: a durable marker crosses the dispatch gap, so an interrupted action is
  reported `delivery_unknown` and never retried. Target-specific effect verification reports
  `verified`, `unchanged`, or `unverified` instead of trusting that the screen changed.
- `wrangle qualify --provider NAME` runs the recorded conformance suite and emits an owner-only
  receipt; only a qualified provider may dispatch, and replay providers are bound to their trace
  digest. Qualification expires after 7 days.
- Read-only Tart guest driver: `windows --vm VM --app APP` and `tart-observe` inspect one guest
  application window, bound to the VM's boot generation, with no mutation path.
- Project-local Pi tool (`.pi/extensions/computer.ts`): a single-call `computer` tool that owns
  the whole loop and releases the window automatically.
- Fixed a dispatch-marker leak where a pre-delivery driver refusal bricked the scope with a
  phantom unresolved dispatch; it now finishes the marker and reports `not_delivered` without
  poisoning the session.

## [0.1.0] - 2026-09-18

- `wrangle run --goal "..." --execute`: a decision loop driven by Jev, a typed-choice model that
  picks one of the actions Wrangle observed. It never writes text — `--literal LABEL=VALUE` supplies
  it, and a fill with no literal stops and asks.
- `--plan GOAL` (repeatable): ordered sub-goals advanced internally on DONE, so a whole form is one
  command instead of one agent turn per click. Measured on Google Flights: 29 steps in ~14s, against
  ten turns and 129s hand-stepping the same task.
- A confidence floor (`--min-confidence`, default `0.5`) that looks again once before handing back,
  because a page half-rendered when the model looked reads as ambiguity. `DONE` and `BLOCKED` are
  held to it too — an uncertain `DONE` still advances a plan, an uncertain `BLOCKED` must earn its
  handoff, since being wrong about them costs very different amounts.
- `--side left|right|top|bottom` parks the window on half a display.
- `--backend mcp` drives `safaridriver --mcp` instead of Apple Events: ~3ms per action against
  ~120ms, behind ~4s of startup, so it only pays off past roughly 28 actions. Experimental — its
  automation tab is backgrounded, and menus animated on `requestAnimationFrame` do not respond.
- `BLOCKED` is held to its own floor (0.6) that `--min-confidence` can raise but not lower, and a
  weak one gets two further looks with a widening pause before it is believed. A control that has
  not rendered yet is not a dead end, and lowering the floor to help an underconfident click should
  not make it easier to abandon the run.
- Every request carries a verification question — is this goal's outcome visible on the page? —
  answered independently of the one choosing actions, and read only to dispute a `DONE`. A confident
  disagreement keeps the leg working; an unsure one is ignored; one that survives three widening
  pauses hands back. `DONE` is the model reporting on its own work and it is optimistic: a plan
  reported success with a requested filter never applied.
- `UNPROVEN` in the transcript marks a claim that did not check out, and does not spend the budget.
- A dispute only ends a run when the leg it disputes has done nothing. A leg that acted is taken at
  its word once it has looked again: the verifier reads one snapshot, the actor knows what it did,
  and abandoning the remaining legs is the more expensive way to be wrong.
- A leg that has not acted yet cannot report `BLOCKED` without confirming it, however sure it is.
  A leg starts the instant the last one ends, so it often looks at a document that is still loading,
  and a half-loaded page does not read as ambiguous — it reads as definite, and reads surer the
  second time. Up to three further looks, widening to 2.5s.
- A second look appears in the transcript as `RELOOK` rather than being silently discarded.
- A `select` is no longer hit-tested before it runs. Styled dropdowns hide the native control under
  an overlay, which made Amazon's sort permanently unactionable; a select is driven by assigning
  value and dispatching input/change, so nothing depends on it being the topmost element.
- A blocked action says which of the four reasons stopped it — gone, read-only, scrolled out of
  view, or behind something else — instead of one message covering all of them.
- The step budget counts work done, not attempts made; stale retries and second looks no longer
  spend a leg's allowance, with a separate spin cap for loops making no progress.
- Waiting is an operation the model can choose rather than a fixed pause, and the settle poll starts
  impatient and backs off only when the page proves it is churning.
- The page is watched while Jev is thinking rather than before the request, so proving it has gone
  still is free: it fits inside a wait the step was making anyway. A rejected decision then has a
  fresh read already in hand and costs one more request instead of a request and a read.
- Fixed: the settle budget had never applied. The CLI always sent the key, so `fetch("steady", 0.2)`
  returned the `nil` that was there, `nil.to_f` is zero, and the backoff after a stale retry was
  multiplying that zero by two. No decision had waited for a page in months.
- A rejected decision says which part of the guard moved — the document, the route, the viewport, a
  field elsewhere, the target itself, or the content around it — instead of reporting that something,
  somewhere, changed.
- The route comparison drops the query string. Sites rewrite it constantly to hold state (a flights
  form puts the itinerary in `?tfs=` and rewrites it on every keystroke), and comparing the full URL
  rejected decisions about controls that had not moved. Removed that rejection reason entirely.
- A fill is checked against its target like a click, instead of falling back to the whole-page
  marker, which compares the title, every word of text and every action on the page.
- On the flights form: **0.67 wall seconds per decision, against 1.04**; a rejected decision costs
  428ms against 695ms; reading the page costs 38ms per decision against 120ms. The rejection rate
  barely moved (27% to 25%) — what remains is the page genuinely changing, and re-deciding is the
  right answer to that. Removing the retry backoff was tried and reverted: rejections went from 4.3
  to 7.3 a run.
- Unit tests for the three pieces that had only been covered through the loop: the action space, the
  decider, and the MCP bridge. The bridge's run against a fake `safaridriver --mcp` speaking real
  JSON-RPC over a real pipe, so a silent server, a dead one, and a document that took the installed
  runtime with it are all exercised rather than described. Nine deliberate mutations — folding
  actions by node, per-option select targets, the argmax and sum checks on a distribution, reading
  an unnamed head, retrying a mutation whose runtime vanished — were each confirmed to fail a test.

- Initial Safari backend: scoped windows, snapshot observations, guarded actions.
- Interactive sessions: a background server holds one window behind a socket in `~/.wrangle`, so
  `observe` and `act` are separate shell commands against the same page.
- Every action reports what moved — appeared/gone controls, text and scroll deltas, and an explicit
  "nothing changed" — so a caller can tell a click that worked from one that did not.
- `--settle` polls until the page stops changing rather than sleeping a guessed interval, and
  waits out a quiet floor first so a click that navigates is not mistaken for one that did nothing.
- Distinct exit codes separate "observe and retry" from "this session is over".
- `skills/wrangle`: an Agent Skill so an AI agent drives Safari by shell command, not by script.
- Fixed the test fixture emitting `scroll` as an integer where Safari emits `{y, height}`.
- Tests cover 98% of lines and 95% of branches, measured and enforced with Ruby's own `Coverage`
  module — no coverage gem, since adding a dependency to check that Wrangle has none would undercut
  the claim. Getting there found three real defects: a client that raised a raw `Errno::EPIPE` when a
  session died mid-write instead of saying the session had gone, a `--version` flag that did not
  exist despite the `version` subcommand doing, and a test suite that could reach the real Jev
  endpoint and spend money whenever a test forgot to pass a fake.
