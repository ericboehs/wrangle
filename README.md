<h1><img src="docs/images/banner.webp" alt="wrangle: computer use for AI agents, on macOS, Linux and VNC" width="100%"></h1>

[![CI](https://github.com/ericboehs/wrangle/actions/workflows/ci.yml/badge.svg)](https://github.com/ericboehs/wrangle/actions/workflows/ci.yml)
[![Gem Version](https://img.shields.io/gem/v/wrangle.svg)](https://rubygems.org/gems/wrangle)

**Full computer use for AI agents, run from your Mac: Safari, macOS apps, Chromium, Linux apps and whole VMs.**

Wrangle shows an agent what is on the screen as a numbered list, lets it act on one item at a time, and
reports what changed. Use as much of the computer as the job needs:

| To drive | Use | What it needs |
|---|---|---|
| A Safari window on this Mac | [`open`, `attach`, `act`](#two-ways-in) | *Allow JavaScript from Apple Events* |
| An app window on this Mac | [`attach --app`](#scoped-macos-alpha) | Accessibility permission |
| A Chromium page, on any system | [`--backend cdp`](#backends) | its DevTools port |
| The whole screen of a VM, Linux or macOS | [`wrangle vnc`](#vnc-surface) | a VNC server |
| One app on a Linux desktop, by its controls | [`wrangle atspi`](#linux-apps-over-at-spi) | accessibility turned on there; ssh unless run there |

It works with the real thing. Safari is the browser you are already signed in to, not a test copy like the
one `safaridriver` opens, and a window you hand over stays yours to watch, keep or take back. The core
is Ruby with **no gem dependencies**. Wrangle runs on macOS; on a Linux desktop its first parts
[work too](#running-on-linux).

**How much it holds back depends on the tool.** On this Mac, a session stays in the one window you gave it
and [refuses to guess](#what-it-refuses-to-do), and app actions that look consequential wait for approval.
`wrangle vnc` can do anything a person at that screen could, and `wrangle atspi` anything in the app it is
pointed at. Neither asks first, so give them a machine and an account you are happy for an agent to use.

## Demo

[![An agent sorting a spreadsheet on a Linux VM, beside a list of what it did](docs/images/demo.webp)](https://youtu.be/mw2lwcOT91c)

[Watch on YouTube](https://youtu.be/mw2lwcOT91c) (9:39): an agent does six LibreOffice tasks from the
[OSWorld](https://github.com/xlang-ai/OSWorld) benchmark on a Linux VM with `wrangle vnc` and `wrangle atspi`,
twice. It passed 11 of 12, scored by OSWorld's own checkers. The film plays at 1.8× speed; its clock shows real
time.

> **Release status:** 0.12.1 includes the stable Safari engine described below and the macOS desktop
> alpha: scoped AX computer use (`wrangle task`, `attach`, `act`, batch `steps`, `preview`,
> `execute`), the hybrid planner, bound approval, lookup tabs (`open --tab-of`), secrets on screen
> as placeholders (`copy-secret`), window placement (`place`), close-ups (`screenshot --ref`/
> `--region`), batch actions (`steps --batch`), the agent pointer, drag to look around, the `youtube`
> tool, provider qualification (`wrangle qualify`), the VNC surface for any VM (`wrangle vnc`:
> OCR + icon-detector refs, local grounding with escalation, macOS guests, a persistent session),
> Linux apps by name over ssh or on the desktop it runs on (`wrangle atspi`), a Hyprland desktop's own screen,
> keys and pointer (`wrangle here`), and plain requests without a model (`wrangle do`), on a VM, on this Mac or on
> Hyprland, voice sessions on the Mac (`wrangle voice`) and a first voice on Linux.
> The pi `safari` and `desktop` tools and the `wrangler` agent ship in the pi package; the older
> `.pi/extensions/computer.ts` tool is project-local to a source checkout, not part of the gem. The controlled Finder/Settings/Slack gate passes on
> the alpha host through the exact-window native driver; see
> [`docs/evaluations/macos-alpha-acceptance-2026-09-19.md`](docs/evaluations/macos-alpha-acceptance-2026-09-19.md).

```ruby
require "wrangle"

Wrangle::Safari.open("https://example.com", display: 1) do |session|
  page = session.observe
  link = page["actions"].find { |a| a["label"] == "Learn more" }
  session.act(link, page)
  puts session.observe["title"]   # => "Example Domains"
end
# the window Wrangle opened is closed here; a window you handed it never would be
```

## Install

Requires macOS and Ruby 3.2+:

```bash
gem install wrangle
wrangle --version
```

Or add `gem "wrangle"` to your Gemfile. Each path has its own setup:

**Stable Safari path:** Requires Safari. Enable **Safari → Settings → Advanced → Allow JavaScript
from Apple Events**. Approve the first Apple Events permission prompt (or enable your terminal under
**System Settings → Privacy & Security → Automation**). Wrangle will not change either setting for
you. The Safari examples below use this path; it does not require desktop Accessibility permission.

**macOS desktop alpha:** The gem ships a Swift helper for one exact app window. You need Swift
available at `/usr/bin/swift`, and must grant your terminal **Accessibility** permission under
**System Settings → Privacy & Security → Accessibility** (macOS 27.3 calls that list **System & App Protection
Override**). Run `wrangle doctor` to check readiness.
Goal-driven `wrangle task` uses Jev by default and needs `JEV_API_KEY` (or `TYPESAFE_API_KEY`). A
provider must pass `wrangle qualify` and supply its qualification receipt before it can mutate an
app; without that, it can assess but not act. See [Scoped macOS alpha](#scoped-macos-alpha) for the
CLI workflow and safety limits. The Pi `computer` tool is available only in a source checkout.

**A Linux desktop or a VM:** no macOS permission is needed, since nothing on this Mac is driven.
`wrangle vnc` needs Swift at `/usr/bin/swift` (it builds its client on first use) and a VNC endpoint with
a password file. `wrangle atspi` needs ssh to the desktop's user, unless it runs on that desktop, and `python3` with the AT-SPI bindings
there: `python-gobject` and `at-spi2-core` on Arch, or `python3-gi`, `gir1.2-atspi-2.0` and
`at-spi2-core` on Debian and Ubuntu (untried). See [Linux apps over AT-SPI](#linux-apps-over-at-spi).

## Two ways in

**A window Wrangle opens.** It owns this one, so it may close it.

```ruby
session = Wrangle::Safari.open("https://example.com", display: 1)
session = Wrangle::Safari.open("https://example.com", bounds: [0, 0, 1200, 900])
```

**A window you hand over.** Already open, already signed in, already where you left it. Wrangle will
never close it and never navigate it.

```ruby
Wrangle::Safari.windows(titles: true)
# => [{"window_id"=>26081, "tabs"=>4, "display"=>0, "title"=>"Home / X", ...}]

session = Wrangle::Safari.attach(window_id: 26081)
```

Titles and URLs identify a tab to whoever owns it, so `windows` omits them unless you ask.

## Observing

`observe` returns one snapshot of the scoped tab:

```ruby
page = session.observe

page["url"]         # "https://example.com/"
page["title"]       # "Example Domain"
page["text"]        # visible text, capped at 6000 characters
page["scroll"]      # {"y" => 0, "height" => 997}
page["fingerprint"] # sha256 over url + text + actions + scroll
page["actions"]
# [{"id"=>"e1", "kind"=>"click", "node"=>1, "role"=>"link", "label"=>"Learn more",
#   "rect"=>{"x"=>384, "y"=>227.2, "w"=>82, "h"=>18.8}, "value"=>""},
#  {"id"=>"wait", "kind"=>"wait", "label"=>"Wait for the page to update"}]
```

The action kinds are `click`, `fill`, `select`, `scroll`, `wait`, `key`, `hover`, `dialog`, `upload`,
and opt-in `drag`. A
`select` is expanded into one candidate per option, so choosing an option means choosing an action
rather than supplying a string the page never offered. The same rule covers the rest: a `key` is
offered only where a person would press it (Enter in a single-line field, arrows in an open
combobox, Escape when a dialog or menu is open), a `hover` only on a control that declares a popup,
and a `dialog` only after the page asked a confirm, naming that exact message.

Radio buttons, checkboxes, switches and menu-item checks show their real state in plain words beside
the label (`[selected]` / `[not selected]`, `[checked]` / `[not checked]`, `[mixed]`), never the form
value `"on"`. When the state cannot be known, nothing is shown.

Every usable `input[type=file]` is listed as an `upload` action, including inputs hidden by CSS,
inside open shadow roots and same-origin frames, with the label text or nearby button, `accept` and
`multiple` in its label. Disabled file inputs are skipped.

The walk enters open shadow roots and same-origin frames, and maps their geometry to the top
viewport, so web components and embedded editors are observed like the rest of the page. A
cross-origin frame cannot be read; the observation counts them in `frames_skipped`.

**What Safari itself asks.** A question such as “Do you want to allow downloads on …?”, for your location or microphone, or
whether to leave a page is Safari's, not the page's. On macOS a session reads it through Accessibility, which the terminal
has to be allowed. While it is up, `observe` and `act` show its text and buttons in place of the page, and nothing else works
in that window: page actions, `text` and screenshots are refused. *Cancel* and *Don’t Allow* are
pressed at once. Any other
button is refused at first, with the exact question; `wrangle act REF --approve` then presses it, once, and only if Safari
still asks the very same. “Leave this page?” is an alert of all of Safari, which may be about another window, so there every
button needs that yes. Approve only what you were asked about. A sign-in prompt can only be cancelled, and a prompt can't be
answered in `steps` or by `wrangle run`, which stop there. Text that comes from the page (an alert) is marked as its own words.
Not with the `mcp` and `cdp` backends. A prompt with something to fill in is for the user. If prompts can't be read, for example because the window is on another desktop, a note
says so once and the rest works as before.

Page dialogs never block. While a session holds a document, an alert is noted, a confirm is
answered Cancel, and a prompt is answered with nothing; each lands in the observation's `dialogs`.
Allowing a confirm arms one answer for one message, and the control that asked is pressed again.

```ruby
session.read(offset: 0, limit: 20_000)   # the whole page's text, a page at a time
session.screenshot("/tmp/window.png")    # a PNG of exactly the scoped window
```

## Acting

```ruby
session.act(action, page)                    # click, select, scroll, wait, key, hover, dialog
session.act(action, page, text: "Lisbon")    # fill
session.act(action, page, files: ["/path/to/report.pdf"])  # upload
session.fresh?(page, action)                 # check without mutating
```

`act` takes the action **and** the observation it came from. That pairing is the whole point: an
action must be an exact candidate from a page that is still the page you saw.

An `upload` gives the file input the file directly, without opening the Mac's file picker, so nothing
takes keyboard focus and Safari need not come to the front. Wrangle reads
the file in Ruby, sends it in base64 chunks through the bridge, builds a `File` in the page with the
right name and MIME type, assigns it through `DataTransfer`, and dispatches bubbling, composed `input`
and `change` events. It verifies that the input took the file with the right name and byte size at the
moment of assignment (a page that clears the input in its `change` handler still counts as taken) and
reports exactly that; it does not claim the site finished uploading. Chunks are dropped when done or
on failure, and the total is capped at 128 MiB (1 MiB per chunk). With `--backend cdp` the contents
travel the same way, so the browser may run on another machine. The MCP backend refuses uploads.

Uploading sends a local file to a website, so the path must come explicitly from the caller. Symlinks
are resolved first, then hidden files and anything under a hidden directory, `~/Library` (except
`~/Library/Mobile Documents`), and key or credential file types (`.pem`, `.key`, `.p12`,
`.keychain-db` and similar) are refused with a reason. Only the file name and size are reported, never
the contents. Only upload a file the user named or asked for; never upload screenshots or a file a
web page asked for on its own. Use `act` with `--file` on the `upload` ref instead of clicking a
button that opens the Mac's file picker, since a picker blocks the window and the tool cannot work
inside it.

## What it refuses to do

This section is about Safari and macOS app windows; `wrangle vnc` and `wrangle atspi` refuse stale refs but
do not judge what an action would do.

This is the interesting part. Wrangle fails closed, and every refusal below is a distinct exception
rather than a return value you can forget to check.

**It will not act on an action you made up.** An action must be an exact, unambiguous candidate from
the observation you pass alongside it. Change one field — a node id, a value — and it raises
`ArgumentError` without dispatching anything. If two candidates share an id, it refuses rather than
picks. This is the boundary that keeps model output from becoming instructions: a decision may only
name something the page was just seen to offer. Model output never becomes JavaScript, a selector, a
coordinate, a key command, or an option value that was not observed.

**It will not act on a page that moved.** Before every mutation, Wrangle re-checks the target: a
`guard` for anything aimed at an element (click, select, fill, hover, key), a page-wide `marker`
for scrolls and waits. If the page shifted between your observation and your decision, you get
`StalePage`, saying which part moved, and nothing was dispatched. Observe again. A fill overwrites
its field, so the field's own text changing under it (an editor that reformats, a page that keeps
rewriting it) does not count; the same element, its role, its read-only and disabled state, the
document and every other field still do.

**It will not lose track of which window it was given.** Scope is one window id, one tab position, one
expected URL, and one document epoch. If the window you handed over gains a tab, or a different tab
becomes current, or a handed-over tab replaces its document, you get `ScopeLost` — and the session is
finished. It does not search for a replacement window, because the window it was given is the only
window it was given. A window Wrangle opened *is* allowed to navigate; a window you lent it is not.

**It will not retry a mutation to find out whether it landed.** Every action carries a nonce and the
page records a phase against it. If the reply goes missing, Wrangle reads the nonce back and resolves
what actually happened. It never repeats the action. If the outcome still cannot be established you
get `DeliveryUnknown`, the session is poisoned, and — since it can no longer describe what it would be
closing — it leaves the window open.

**It will not close a window it did not open.** `attach` sessions never close anything. Even an owned
window is left alone if it gained tabs in the meantime.

**It will not start when window ids are ambiguous.** Window ids are only unique within one Safari
process, and `safaridriver` is fond of leaving extra ones behind. More than one running Safari and
Wrangle refuses to start, rather than address the wrong browser. Override with
`allow_multiple_safari: true` if you know what you are doing.

```ruby
Wrangle::Error            # base
├─ Wrangle::BridgeError   # the osascript bridge failed
│  ├─ Wrangle::BridgeTimeout
│  └─ Wrangle::BridgeCallError  # #code, #scope?
├─ Wrangle::ScopeLost        # terminal: the window/tab/document is not the one you gave
├─ Wrangle::DeliveryUnknown  # terminal: an action may or may not have landed
└─ Wrangle::StalePage        # recoverable: observe again
```

## Secrets on screen

An agent often makes something it should not read: an API key a site just created, a token in a
settings page. Wrangle keeps those out of everything it hands back, and lets the agent pass one on
without seeing it.

- **Placeholders.** Each distinct secret becomes `⟦secret 1 · 51 chars · sha 3f9a1c⟧` in every
  reply: observations, page text, act results, errors, Safari and desktop alike. Detection is
  generous on purpose: known formats (OpenAI, Anthropic, GitHub, GitLab, Slack, AWS, Google, Stripe,
  1Password service tokens, JWTs, private keys), long random-looking tokens, and shorter or hex
  tokens right after a label such as "API key", "token" or "secret". A git SHA, a UUID or a slug is
  left alone.
- **Screenshots.** Before a picture's path is returned, every secret on it is painted over with a
  black box labelled `secret N`: where the page draws it (from the DOM), and anywhere text
  recognition reads one off the pixels, which also catches what an app draws itself.
- **Models behind Wrangle.** The Jev, OpenAI and planner deciders get the same placeholders, and
  the audit log scrubs anything that slips into it.
- **Copying.** `wrangle copy-secret N` (the tools' `copy_secret`) puts the value behind a
  placeholder on the clipboard, marked concealed and transient so clipboard managers skip it, and
  clears it after 60 seconds unless something else was copied since. The reply is only a receipt:
  the handle, the length and the hash prefix.

The value never leaves the session server's memory except into the clipboard. A site's own Copy
button works too, since Wrangle never reads the clipboard.

## Speed

Measured against a real Safari on an M-series Mac, median of five runs:

| Step | Time |
|---|---:|
| Start the bridge, open a window, bind the document | 718 ms |
| First observation | 34 ms |
| Subsequent observation | 33 ms |
| One action | 84 ms |
| Close | 140 ms |

So a decision loop costs about **117 ms per act-and-observe step**. For comparison, the same work over
Safari's MCP server measured 9,059 ms to start and 1,327 ms per action — roughly 12× the startup and
16× the per-action cost.

The reason is that an Apple Event costs about **17 ms flat**, no matter how much data it carries, so
the only optimisation that matters is sending fewer of them. A read costs two events (one scope guard,
one evaluation) and a mutation costs four. The page scripts are shipped once at startup instead of
~12 KB per call, unresolved specifiers are addressed rather than resolved, and nothing reads window
bounds on the hot path.

## Scoped macOS alpha

The alpha keeps the same observe → propose → execute boundary for one exact application window. A
shipped Swift helper owns window/process/display discovery, Electron accessibility setup, bounded AX
observation, and native dispatch. There is no `agent-desktop` runtime prerequisite. Native refs remain
bound to one snapshot and scope, actions revalidate the exact process/window/AX target, and delivery
is still verified independently afterward. A locked login session is reported as unavailable rather
than treated as an empty or broken AX tree.

The primary interface is one natural task. Wrangle selects the only or uniquely focused app window,
runs at most eight typed decision/action cycles internally, verifies every delivered action, releases
its lease automatically, and leaves the application window open:

```bash
wrangle doctor
wrangle task --app Finder --goal "Open Search in the disposable Finder window"
```

`windows`, `attach`, `observe`, `drill`, `preview`, `execute`, and `close` remain debug and conformance
interfaces; an outer agent does not orchestrate them during a normal task. A matching stored UI skill
is applied inside the task; see [Stored UI skills](#stored-ui-skills).

Desktop tasks use Jev when neither `--provider` nor `WRANGLE_DESKTOP_PROVIDER` is set. An explicitly
configured provider overrides that default, and Wrangle never falls back between providers. No provider is
mutation-qualified merely because its API is compatible. Qualification receipts are bound to the canonical
suite and provider/model, to the exact configured endpoint for Jev, and to the exact trace digest for replay;
they expire after seven days:

```bash
wrangle qualify --provider replay --provider-trace trace.jsonl --output qualification.json
wrangle task --app Finder --goal "Open the fixture" --provider replay \
  --provider-trace trace.jsonl --provider-qualification qualification.json
```

A task invocation authorizes only its necessary reversible actions. Internally each action still uses
a revision-bound one-shot proposal. Consequential actions stop before delivery, and uncertain delivery
terminates the task without retry. Text must be an exact quoted goal span or named literal;
credentials are always a handoff. If multiple AX targets expose the same visible role, label, value,
states, and operation, Wrangle omits that operation from every match rather than resolving the tie
with an opaque ref, path, or list position.

In a source checkout, the stdlib-only
[macOS acceptance harness](docs/evaluations/macos-app-compatibility.md) probes exact windows without
retaining UI content. `script/macos_accept finder --runs 5` checks one profile;
`script/macos_matrix --tier core --runs 5` checks a compatibility wave. App preparation and bounded
provider tasks are separate opt-in flags, and the checked-in task profiles permit zero delivered
actions. `script/tart_vm` creates, preflights, snapshots, starts, stops, and explicitly resets
disposable Tart acceptance VMs; clone/snapshot refuse replacement and reset requires `--replace`.
Clone and reset default to the validated `wrangle-provisioned-base-v2`; it, the original
`wrangle-provisioned-base`, and the Pi-enabled `wrangle-pi-base` are protected from reset replacement.
The guest preflight rejects a
running or login-restored Setup Assistant. `start` must pass that check
before returning a fixture as ready, and `snapshot` preflights and stops its running source before
preserving it. `script/tart_vm up` boots the bench VM (`--name`, default `wrangle-bench`) headless
with the repo shared as `wrangle:<repo root>` (`--dir PATH` overrides the checkout the script lives
in, for example `--dir ~/Code/github.com/ericboehs/wrangle`), so the guest sees
`/Volumes/My Shared Files/wrangle`. If the VM is already running it checks that share from the
guest and only stops and reboots when it is missing; it waits (default `--timeout 180`) until the
guest answers `tart exec`, `who` shows a console user and the share is visible, then reports the
guest IP (`tart ip`). It never clones, resets or deletes VMs. The experimental read-only guest
backend requires both scopes explicitly:

```bash
wrangle tart-observe --vm wrangle-acceptance --app Finder
wrangle attach --vm wrangle-acceptance --app Finder --session guest
```

It verifies the VM boot generation around every guest-helper request and has no mutation or host-pixel
fallback. Guest sessions expose observe/drill/inspect, identify themselves as read-only, and return a
`not_delivered/read_only` receipt for every execution attempt. See
[ADR 0004](docs/adr/0004-tart-guest-driver.md).

Pi discovers [`.pi/extensions/computer.ts`](.pi/extensions/computer.ts) in this checkout. Users can
ask naturally:

> Check the #notifications channel in Acme Slack.

The agent calls `computer` once with only the natural goal and application name. Wrangle performs
window selection, progressive observation, typed decisions, proposals, dispatch, verification, and
cleanup internally; users and the outer agent never handle window IDs, refs, proposal IDs, revisions,
or receipt vocabulary. Consequential actions stop before delivery and can be resumed once by a bound
approval (below). Every other result releases Wrangle's exclusive lease at once, and every result
deliberately leaves the user-owned app window open. Policy remains in Wrangle rather than the extension.

### Bound approval

When a task stops with `status: "approval_required"`, the result carries the agent-facing
`pending_action` (operation, role, label, and for typed text only `{source, characters}`) and a
tool-facing `binding` that the `computer` tool strips before the agent sees it:

```json
"binding": { "proposal_id": "…", "scope_id": "…", "revision": "…", "ttl_seconds": 300,
             "session": "task-…", "pending_text": "exact text the driver will type",
             "pending_summary": { "app": "Messages", "operation": "PRESS", "role": "button",
                                  "label": "Send", "typed_text": "text this task typed earlier" } }
```

`pending_summary` is on every consequential binding so the person can see what they are approving.
Its `typed_text` holds the exact text the action would type, or else the text this task most recently
typed in the window (for example, the message a Send would send), or else `null`. `pending_text`
appears only when the action itself types (SET_TEXT). It is exactly the stored proposal text: an
explicit literal or an exact quoted goal span. A child process keeps the session, the exclusive lease,
and the in-memory proposal live on the session socket for at most 300 seconds. While parked, that
socket accepts only `approve`, `decline`, and the read-only `status`. Every other op gets a
`ParkedSession` refusal and changes nothing. A client must send its request line within 5 seconds,
and never later than the TTL. One bound request resolves it:

```bash
wrangle approve --session S --proposal-id ID --scope-id ID --revision REV --json   # sends approve: true
wrangle decline --session S --proposal-id ID --scope-id ID --revision REV --json
```

Approve delivers that one stored action at most once (no rewrites of operation, ref, text, label, or
candidate) and returns a `wrangle.receipt.v1` plus bounded evidence. Decline sends nothing and returns
a `refused/declined` receipt. Other outcomes are `wrangle.approval.v1` with a `status`:

| status | reason | meaning |
|---|---|---|
| `approval_lost` | `stale_target` | the window changed; spent, nothing sent |
| `approval_lost` | `lost_scope` | the window or process is gone; spent, session poisoned |
| `approval_lost` | `unknown` | the request does not match the binding; the real approval stays live |
| `approval_lost` | `consumed` | already declined, delivered, expired, or spent |
| `approval_expired` | `expired` | more than 300 s since the stop; spent |
| `session_locked` | `session_locked` | the Mac is locked; retryable with the same binding until the TTL |

Every terminal outcome releases the lease and the child exits. After it exits, a CLI call fails with
exit 5 `No wrangle session`; the tool reports that as `approval_expired`. The socket is created 0600 in
an owner-only (0700) directory, which keeps other users out but not other processes of the same user,
and the event log records binding fields only as salted, truncated hashes.

## CLI

```
$ wrangle windows --titles
   26081  display 0    4 tabs  Home / X
   33389  display 1    1 tab   Are we the Krell? - YouTube

$ wrangle displays
0  x=0       y=31      1440x2529
1  x=-1920   y=351     1920x1080
```

## VNC surface

`wrangle vnc` drives a VM through a headless RFB/VNC connection: no window opens on the Mac, and
the host cursor never moves. Screenshots come from the framebuffer; input goes as RFB pointer and
key events. The first call builds `wrangle-vnc` with SwiftPM and caches it under `~/.wrangle/bin`,
keyed by a digest of `vnc/**/*.swift` and `vnc/Package.swift`.

```bash
# endpoint defaults to $WRANGLE_VNC; password file to $WRANGLE_VNC_PASSWORD_FILE
wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass info
# size 1920x1080  name QEMU (omarchy)
wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass screenshot /tmp/shot.png
wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass click 640 360 --button right
wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass key super+return
wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass type "echo hi\n"
wrangle vnc --endpoint 127.0.0.1:5912 --password-file ~/.wrangle/vnc/vm.pass observe --shot /tmp/obs.png
```

Commands: `info`, `observe [--match RE] [--min-confidence F] [--shot OUT.png]`,
`screenshot OUT.png [--region X,Y,W,H]`, `click X Y | click --ref N | click --says TEXT`,
`move X Y | move --ref N`, `drag X1 Y1 X2 Y2 | drag --from-ref A --to-ref B [--steps N]`,
`scroll X Y | scroll --ref N | scroll --says TEXT [--dy N] [--dx N]`,
`type TEXT [--paste] [--paste-key COMBO]` (a literal `\n` presses Return),
`key COMBO` (for example `ctrl+shift+t`, `alt+f4`, `Escape`, `F5`),
`steps --batch JSON` and `ground DESCRIPTION [--shot OUT.png] [--click]`.
Every input command also accepts `--shot OUT.png` and `--settle SECONDS` (by default until the screen is quiet) to capture
after acting; `click`, `type`, `key`, `scroll`, `drag` and `steps` also take `--observe`, which builds and
prints the same refs as `observe` from the post-action frame in the same session, saves the
observe state for `--ref`, and writes the annotated PNG to `--shot`. `--match RE` works on those
`--observe` replies too: it lists only refs whose text matches (case-insensitive) and adds a
count line such as `refs 12 of 104 (match Rule|password)`; ref numbers are kept, so `click --ref
N` still works for an unlisted ref. Input `--observe` also takes `--brief`, which lists only refs
whose text is new or changed since the previous saved observe state (matched by normalized text
plus box overlap or nearby position; `[icon]` refs count as changed only when new) and refs within
12% of the screen width of the input point (click/scroll at x/y or ref centre, drag end point,
type/key at the last pointer position the session knows), capped at 40 refs with changed first,
then nearest. It prints a header such as `refs 23 of 104 (brief: 15 changed, 8 near the input;
observe or match for the rest)`; with no previous state it falls back to the full list, and an
explicit `--match` wins over `--brief`. The new state is saved in full either way, so `click --ref`
still works for unlisted refs. Coordinates are framebuffer pixels; values outside the framebuffer exit 2. Exit
codes: 0 ok, 1 a `steps` batch stopped before a changed ref or unresolved `says`, or a
`click`/`scroll --says` could not pick one match, 2 usage or a bad argument, 3 no or stale observe
state (observe again), 4 no point from the grounder (its reply is printed), 5 connect, auth or
protocol failure. VNC password authentication
(RFB type 2) is supported alongside None and Apple DH; the password is never printed.

`steps --batch JSON` runs 1 to 16 input steps in one command. The JSON is a list of objects:
`{"action":"click","ref":N | "x":..,"y":.. | "says":"Sort Ascending","button":"left","count":1}`,
`{"action":"type","text":"..."}`, `{"action":"key","key":"cmd+return"}`,
`{"action":"scroll","ref":N | "x":..,"y":.. | "says":"Sidebar","dy":1,"dx":0}` and
`{"action":"drag","from_ref":A,"to_ref":B | "from_x":..,"from_y":..,"to_x":..,"to_y":..}`; each
takes an optional `"wait"` of 0 to 5 seconds after it. Every step has the same meaning, validation,
typing and paste behaviour as the single command, and the whole batch is validated before anything
is sent (bad JSON, unknown action or field, missing field, bad key combo, bad ref or off-screen
point exits 2 or 3 and sends nothing). All refs come from the last observe. Before a later step
that uses a ref, the current frame is compared with the frame from before the batch in the ref's
box (padded 6 px); if the screen changed there materially, the batch stops before that step,
sends nothing for it, still observes and returns the refs and shot, and exits 1. The comparison
uses edge maps, so a blinking cursor, hover highlight or mouse pointer does not stop it while a
menu, dialog or scroll does. A `says` target (`click` or `scroll`, not `drag`) reads the current
screen with the same Vision OCR as `observe` (text only) when the step runs. It matches
case-insensitively with collapsed spaces and ignores a trailing `…` or `...`: an exact line wins,
else the query as whole words inside a line, clicking the middle of the matched words (not the
line). If several places match, the one new or changed since just before the previous step wins
(an opened menu item against the same words behind it); otherwise the batch stops and lists them, numbered from the
top and left to right in a row. `"number":2` on a `click` with `says` takes the second of those (`-1` the last).
Four or more words also match a title that runs on over the lines right below, and the click goes to its first line.
Only if nothing reads exactly so does punctuation around words stop counting ("M6 chip" for "M6 chip,").
If the only match was there before the previous step, it waits up to 1 s for a new one, in case a menu is
still opening.
If nothing matches it retries for about 2 s, re-reading only after the screen changed, then stops
with "could not read ... on the screen". `click --says TEXT` and `scroll --says TEXT` work the same
way as single commands and exit 1 when they find several or none, printing what was found.
Steps with x/y, keys and text are sent as asked. Between steps it waits briefly (0.2 s, longer for
typed text and on a macOS guest) unless the step's `wait` says otherwise; after the last step it
uses the normal `--settle`. It prints one line per step such as `step 1 click "File" ok`,
`step 2 click "Sort Ascending" at 212,340 ok` or
`step 3 click "Sort" STOPPED: the screen changed there; look again`, then
`batch   2 of 4 done`, then one observation and annotated shot if `--observe`/`--shot` are
given. Typed text is shortened in the step lines and never printed anywhere else.

`type` splits its text into runs: printable ASCII and Latin-1 (and newline or a literal `\n`) are
typed as key events as before; runs with other characters (emoji, symbols outside Latin-1) are set
on the guest clipboard and pasted with the paste shortcut (`cmd+v` on a macOS guest, which
`--username` implies; `ctrl+v` otherwise; `--paste-key COMBO` overrides it). `--paste` pastes the
whole text instead of typing any of it. The previous clipboard is not restored. Clipboard setting
prefers `WRANGLE_VNC_CLIPBOARD_CMD`, a host command that receives the text on stdin and sets the
guest clipboard (for a Tart VM: `tart exec -i wrangle-bench env LANG=en_US.UTF-8 pbcopy`; `LANG`
keeps `pbcopy` from decoding UTF-8 as MacRoman); otherwise it uses the Extended Clipboard
pseudo-encoding (UTF-8, TigerVNC/RealVNC) when the server advertises it, or Latin-1
`ClientCutText` for a Latin-1 run. macOS Screen Sharing supports neither RFB path — probed
2026-12-21: it sends no Extended Clipboard caps, while `pbcopy` over `tart exec -i` pastes emoji
correctly — so a macOS guest needs `WRANGLE_VNC_CLIPBOARD_CMD`. `ClientCutText` does not set its
clipboard either: on 2026-12-22 it left the guest's clipboard empty.

For a macOS guest's Screen Sharing, pass `--username NAME` (or set `WRANGLE_VNC_USERNAME`): the
password file then holds that account's password, the login is Apple's (RFB security 30), and a
server offering None is refused. macOS limits apply, and macOS ignores input sent in the first
2–3 s of a session, so Apple-session input waits until the session is 3 s old
(`WRANGLE_VNC_INPUT_DELAY` overrides the wait; it applies to other servers too). Sessions keep a
1.5 s gap after the previous one ended (the Mac closes a session started sooner), and a command
that fails that way before sending any input is retried once. Screenshots after input apply
incremental updates until the screen is quiet, because a Mac never sends a full repaint.

For requests that need no thought, `wrangle do` asks no model. It looks each phrase up and sends the keys, so a
shortcut takes about a second:

```sh
export WRANGLE_VNC=127.0.0.1:5912 WRANGLE_VNC_PASSWORD_FILE=~/.wrangle/vnc/vm.pass
wrangle do "next tab"
wrangle do "new tab, then open example.com"
wrangle do "go to the second tab"     # the first to the eighth, or the last
wrangle do 'click File, then click "Save As", type "report" and press enter'
wrangle do "open calculator"          # Linux: WRANGLE_VNC_LAUNCHER=super+space (the guest's launcher key)
wrangle do "undo" --dry-run           # prints the steps instead
```

It refuses the whole request, before sending anything, if any part is not one it knows. It does not check which app
is in front: "reload" sends `ctrl+r` to whatever has the focus.

"Then", "and" and commas separate the steps. Text after "type" needs no quotes: it is taken whole, commas and "and"
included, up to a "then" (`type hello, world and more then press Return` is two steps). An "and" or a comma also ends
it when a command comes right after: press, hit, click, scroll, type, open, launch, hide or switch to with a word
after it, "go to" an address or a tab, or a whole phrase such as "select all", "copy it" or "close this tab". So
`type hi and press enter` presses Return, and `type we sang and hit the road` is refused. A single word such as "paste"
is text there; say "then paste". A send, submit, post, delete, undo, save, reply or publish at the very end of the text
("and send it", "and save", "and post the message") is neither typed nor done: the request is refused, or goes to the
agent where there is one. `type we should post it on Friday` is text. Quotes keep any text whole.

The same requests work on this Mac, with no VM:

```sh
wrangle do 'open TextEdit, then type "Howdy"' --here     # the request opens the app itself
wrangle do "select all, then click Format" --app TextEdit
wrangle do "scroll down" --front                         # whichever app is in front
wrangle do "go to the 2nd tab in Safari" --here          # brings Safari forward first
wrangle do "click Issues" --app Safari --shot after.jpg  # and a picture of the app at the end
```

A click reads the front app's own windows, the menu bar and a dialog on top of the screen (below), never another app's
other windows. If several places say the text it takes the exact one or the one that just appeared. When no text says it (after about 2 s), or several places do, it goes
by the accessibility names in the app's focused window: a button's, link's, row's, tab's or open menu item's title,
description, shown value or help. Two of one name stop it, and so do a control that is turned off or covered, a risky
word in the name that you did not say, and a window too big or slow to read whole in 1.5 s. For the voice agent,
everything the control says of itself is checked for risky words. If several places still say it, it stops and lists
them; `click the second "Add to cart"` then takes that one, counted from the top by what the screen says and never by
those names. When the very first click finds its words nowhere, or in several places, and no name settles it, nothing was
sent and the exit code is 7; when a check stopped it, the code is 1. A target that is described and not named (“click
the one with the M6 chip”, “click the top result”) is refused before anything is sent, as it takes eyes; quotes make any
words a label. Names written with capitals (“The Last Kingdom”) are taken as labels. A request also stops when
another app comes to the front or covers the place to click. Nothing is sent while the screen is locked, and
nothing is typed while a password field has the keyboard.

**Without the mouse where possible.** A plain click by name (`click Rose`, by voice or `wrangle do`, never the agent's)
first looks for a control of the front window with exactly that whole accessibility name, and presses it through
accessibility; your mouse is not touched. It works for buttons, links, checkboxes and tabs in an app's own window. A row
of a table or sidebar with no control of that name is selected instead, and read back: that row and no other. It is
pressed only if the windows of the app were read whole within half a second, nothing else visible there has that name,
nothing covers its middle, and right before the press it, the text of its row and the windows on the screen are still the
same. A control that is turned off is refused. In all other cases the click goes the way described above, usually up to
about half a second later: with a number (“the second …”), a double or right click, a click after a key or typed text
(until the request opens something or scrolls), a click with a later step that waits for text or is a click of another kind, only part of a name (but see below), a risky word in the
name you did not say, an “OK” in a dialog that says something risky or cannot be read, a system dialog, password prompt,
open menu, a sheet or a dialog drawn in the window over it, web pages, browsers and Electron apps, pop-up buttons, text
fields, a row that is selected already, and a row with more steps after it.
Some buttons show one word and are called a whole sentence for accessibility. When the click is the whole request, nothing
is called just what you said and such a button has it in its name, the screen's text is read once. If the words stand there
exactly once, on a line of their own, inside that button and inside no row, field or other control, it is pressed directly,
with the same checks and the rule about risky words for its whole name and help.
In a request with several clicks, the next one waits until the press has changed something outside the control it pressed
and the window has then stayed the same for a quarter of a second, or until a second has passed; for the same name twice
it always waits the second. If its name is not there yet, it looks for about one more second before the mouse takes over;
the mouse then does the rest of those steps, and knows what was on the screen before the press. A window that pauses
longer than a quarter of a second while it loads may still show an old control of that name, which is then pressed.
A see-through cover over a control that accessibility does not report is not noticed, and the control under it is pressed.
A press is never sent twice, even when macOS says it may have failed. If nothing shows within a second that it worked,
the result says so and a longer request stops there; say the same again by voice and the mouse does it. There is less time
to say “stop” than with the mouse; risky words still ask first. An app is taken at its word: one that names a control
differently for accessibility than on the screen gets it pressed by that name. `WRANGLE_DIRECT_PRESS=0`, or
`wrangle voice --mouse`, makes every click go by the mouse, and reads the whole screen for each.

**One of several alike.** `click "Edit" for "Blue Lamp"` clicks the Edit button of the card or row with those words. When
that is not clear, nothing is clicked and the reply lists each place with the text close to it.

**Look once and click.** For a single harmless named mouse click, including the voice agent’s, Wrangle can use the
picture it just read without waiting for hover or reading it again. It checks the front window, pointer, menus and
lock state and tries a short accessibility hit at the destination. If the hit times out, only a picture less than
half a second old can decide; otherwise Wrangle checks again with the pointer there. A last
instant shift can put another control, even a risky one, under the click. Wrangle never retries the click itself.
Use `wrangle voice --careful-clicks` to keep the hover checks. A confirmation, a field, an unnamed target, a dialog,
a menu or a nearby risky or unnamed control keeps those checks by default. Nearby means within 16 points sideways
and one control height (up to 24 points) vertically. A known cover at the words stops the click; a transparent cover
the app doesn’t report can still receive it. A modal page dialog restricts clicks to dialogs; a nonmodal banner
doesn’t block the rest of the page.

On a web page a click that is the whole request goes by the mouse too, but the control is looked for by its accessibility
name first, and only the screen's text on that control is read. That takes a page that has loaded and was read whole, one
link, button, checkbox, tab or lone text label that has the words, and nothing over it. If the words also occur in longer
phrases, one control can win only when its whole name and all the text read on it match: “comments” over “47 comments”.
In that case, unexplained marks just beside the control stop the click too.
If two links or two buttons in sight have that name, or the drawing cannot settle the tie, Wrangle stops and numbers the
places it can read.
A lone label must match exactly under the point. Other cells in its row may hold plain text, like an amount or status,
but no other control or unspoken risk. The whole row is checked when finding the label. The control must also show
the words, unless it is an icon. Other doubts before the mouse moves go to a full screen read. For a unique control
no larger than 64 × 64 points whose text was unclear, one full read without the words is enough to look up its name
again. A detected change of target stops the click. Words that accessibility does not report, in a picture or typed into a field, are not noticed.

When the same words appear in a heading or plain text and on one control, a plain click in a browser picks the control,
even if its name is longer. Every other place must be known to be plain text, not a form label or part of another control.

If neither the screen nor visible names have the words, one plain click can scroll a web page to the only control
with that name, above or below the view. This needs a complete, loaded page and the actual words, never a sound-alike.
If the first full page search already found that control out of view, Wrangle reads the screen once without waiting
for the words to appear. It checks the name again, scrolls once and waits for the control and picture to settle.
It reads the screen anew and clicks only if the same control now shows those words and passes the checks
above. If it is covered or has changed, the page stays where it scrolled. The agent does not scroll this way.
For “click my avatar” or “click my profile picture”, if that first complete page search finds no such name, Wrangle
Voice hands it to the agent without waiting for those words to appear.

**The voice agent's clicks** go by the mouse, which reads the whole screen before the click and, on the careful path,
again with the mouse there. A plain click of its is a press instead when what you said in that request, or in a correction, holds the control's
whole name and only one control has it. All checks of the agent's clicks are made for it too, right up to the press: the
text on the screen level with the control is read, must show those words on it, and must look the same just before. With
anything to ask, a word such as “OK” or “Open” in all the control says or shows, a press of that name that showed nothing,
a row of a list, a click after a right click or after a yes, or any case above that is the
mouse's, the mouse does it as before.

**Rows that move.** Some apps have lists whose rows change places, or show a status that changes by itself. When a row is
a control of its own with exactly the name you said, one of several alike in a list and with no risky word in what it
says, it is pressed directly, for your clicks and the agent's. Wrangle follows the row by its name, not its place: it
looks up to eight times within about a second and a half, longer on a busy Mac, and presses once, when the row is where
it was a moment before. Otherwise it says “what is under the pointer changed; nothing was clicked”.

“Last tab” alone means the previous tab; “go to the last tab” is the one at the end. “Open” and “go to” take app
names and addresses; for something on the screen (“go to the pricing page”) `wrangle do` refuses and the voice app
turns to its agent. Put quotes around an app name that reads like that. Tabs by number, and closing a tab in a named
app, work in browsers and terminals known to have them; elsewhere those keys do other things, so they are refused.
Scrolling turns the wheel over the front window, and says so if nothing moved. “Scroll down” goes about two thirds of
the window's height; “a little” (or “a bit”, “slightly”) a fifth, “half a page” half, “two pages” or “a lot” two whole
heights, up to ten pages, and “scroll to the top” or “bottom” all the way. On Linux the same words turn the wheel by
notches (8 for a plain scroll, 2 for a little), not by the window's height. A VNC guest takes only plain scrolls and
the top and bottom, as keys. A click says so if nothing on the
screen changed within a second, on a VM too; it says nothing when the screen was already moving by itself. Your terminal needs **Accessibility**, and **Screen & System Audio Recording** for clicks. The first click after
installing or updating wrangle can take up to a minute, while macOS prepares its text reader; after that a look
takes about 0.1 s.

**Window placement (this Mac only).** With `--here` or `--front`, and by voice, plain words place the front app's
window, by the positions Raycast has: “left half”, “put this on the top half of my screen”, “top right quarter”, “first
two thirds”, “second fourth”, “bottom middle sixth”, “maximize”, “almost maximize”, “center this window”, “make it
bigger”. “Move it to the left” keeps the size; “put it on the left” is the left half. Also “next display”, “toggle full
screen”, “exit full screen”, “minimize this window”, and “restore”, which goes back to where that window was before
the last move (kept as numbers in `~/.wrangle/window-frames.json`), or brings back the one minimized last. macOS may put a
window elsewhere when it leaves full screen; “restore” then puts it back too. “Next space” presses Control–Right, so that shortcut
must be on in System Settings. An app may refuse a size or place, and then the result says so. Your own Raycast layouts are not known here.

By voice you can name the app: “put the Notes app on the left side of the screen”, “move Safari to the top right
quarter”, “Notes left, Safari right”, or “put Notes and Safari side by side”. This brings the
apps forward or opens them, without typing into them. For 30 seconds after placement, “undo”, “undo that” or
“restore” returns the windows and brings back the original app. A key, click or scroll detected by Voice ends
that shortcut: “undo” is Command-Z again and “restore” works on the front window. “Put it back” or “put them back”
works at any age until another command clears the layout. Wrangle skips windows it cannot identify or whose frames
have changed. Two single placements spoken within 30 seconds of each other, with no other command or input
between them, count as one layout: “put Brindle on the left”, “put Larkspur on the right”, then “undo that”
restores both. Only the last layout is kept in `~/.wrangle/window-undo.json`. Repeating “undo” within 30 seconds
of restoring it, without intervening input or another command, won’t send Command-Z to the restored app.

**Pages and searches by voice.** “Open display settings”, “go to Wi-Fi settings”, “open Bluetooth settings” and
“open the sound settings” open just that installed System Settings page. You can also name pages such as Desktop
and Dock, Date and Time, Software Update, or Screen Recording. “Accessibility privacy settings” opens permissions;
“Accessibility settings” opens the main page. VPN may open Network, and Trackpad may leave the previous page visible.
For “security settings”, “notification settings” and “password settings”, an exact control in the front app takes
priority over the system page. Unknown names still follow ordinary opening rules, including links
and controls in the front app. “Open Settings” still checks the front app. “Google coastal trails”, “search Google for coastal trails”, “search coastal
trails on Google” and “search the web for coastal trails” send the spoken query to Google, not screen contents.
Name a browser (“Google coastal trails in Safari”) or use the front browser, otherwise the default one. These
single requests need no model. Requests like “Google this error” or “Google it” and follow-up tasks such as
“and tell me” instead go to the agent.

You can give a personal address a spoken name (“go to my atlas”), or specify an app spelling when speech recognition
consistently hears another word. These optional top-level tables go beside `agent` in the same private
`~/.wrangle/voice.json` (mode `600`). Links must use HTTPS. App spellings apply to names, not dictated text.
If the file is invalid, Voice reports it once and ordinary app opening still works without links or aliases.

```json
{
  "links": {"my atlas": "https://example.org/atlas"},
  "app_aliases": {"nimbis": "Nimbus"}
}
```

**Dialogs from macOS and other apps.** “Click Continue” also finds a dialog that another process has on top of the
screen, such as the App Store's “Close This App to Update”. One counts when no window covers it and it is either
from a part of macOS that is no app of its own (a dialog or modal window, or a small window with a named button), or
another app's modal window above the front app's. Notifications, menu bar extras, open and save panels, background
windows and Wrangle's own never count. If one of its buttons has exactly the name you said, the click goes there, even
if the front app has the same words. In such a dialog only Cancel, Not Now, Later, Remind Me Later, Dismiss, Deny,
Don't Allow and Don't Open are pressed at once; `wrangle voice` asks before any other button (after your yes to a risky
word such as Restart, this is a second question), and `wrangle do` in a terminal stops there. Such a
button must be the first step of the request. A yes holds for that button in that dialog. A prompt for a password or
Touch ID is never pressed: click it yourself. The words of a prompt are recognised in English only; the usual macOS
prompts are also known by the process that shows them.

**Voice sessions (macOS 26+, Swift 6.2+).** On an older Mac `wrangle voice` says so and builds nothing. Start `wrangle voice --dry-run` to see steps without sending them.
Quit from the menu bar icon, then start `wrangle voice` to act. Tap **Control–Option–Space** once: a session
starts, the microphone stays open and Wrangle’s icon stays up at the top of the screen, with a red dot while it
listens and a bubble beside it for its words. Each sentence is acted on
when you stop talking (about 0.8 s of quiet; one sentence is cut at a minute), with nothing to send. What happened,
and what an agent answers, shows in that bubble: it stays while you go on talking, until
the next result, a question, the next click Wrangle makes or the end of the session. “Stop” puts it away when nothing
runs, and so does Esc for the first 6 to 45 seconds (as long as it takes to read). Your own clicks pass through it. Try “new tab”, “hide Slack”, then “open Calculator, then type 12 plus 7”. Stray single words
are dropped, except “copy”, “cut”, “paste”, “maximize” and “minimize”, unless the agent just asked you something.
When no question is up, “hmm”, “okay, thank you”, “bye” and the like count as silence. They don’t start or steer
an agent or reset the two-minute clock. “Type thank you”, “click Okay” and “um, open Safari” still work.
A sentence said while a local command still runs waits and
runs next (one at a time; a later one takes its place, and the panel says what was skipped). Say **“stop”** (“stop
now”, “I said stop”, “stop typing”: any short sentence with “stop” in it, but not “stop the music”, “the video”,
“the timer” or “recording”), or press Esc, to stop only what is running, even in the
middle of typing: the panel says “Stopped” once it really has;
say **“stop listening”**, tap Control–Option–Space again, or say nothing for two minutes (while nothing runs) to end
the session, which stops everything: actions, the agent and the microphone. Esc is taken only while something runs,
a question is up or a card is being read. If another app starts using a microphone (a call), Wrangle notices within about a second. The session pauses and says so until the other app
lets go: nothing is transcribed, kept or shown meanwhile, the agent holds, and only the keys work: Control–Option–Space, Esc, and Control–Option–Y on a question.
Background audio helpers that use no input device do not count as a call; if macOS cannot say whether one does, it
counts as a call for about five seconds at most. When headphones come or go and stop the microphone, or no sound
arrives for two seconds (four after a change), it is opened again, and a question that was up is a no.

**Opened without `wrangle voice`.** When macOS reopens the app (“Quit & Reopen” after a permission change) or you open
it from Finder, it starts with the options `wrangle voice` last used: `--key`, `--speech`, `--no-vocabulary`,
`--no-speak`, `--no-echo-filter`, `--mouse` and the agent's. It never remembers `--keep`, or anything of a dry run. If it already runs, the second copy
quits by itself within about five seconds. Options it cannot use are refused with a message, not replaced.

**Full auto.** Say “full auto on”, or choose it in the menu bar, and Wrangle stops asking: every question is answered
yes at once, sending, deleting, buying and cancelling included, and so are risky terminal commands such as `rm` or
`git push --force`. Only saving a task and “forget everything” still ask. “Auto” stands beside the menu bar icon
meanwhile. Say “full auto off” to end it; it also ends when the app quits or after an hour without a request. “Stop”
and Esc work as always. What is never allowed stays refused, such as password fields and blocked apps. Use it only for pages you trust:
nobody checks a step that a page tricked the agent into.

**Questions are answered by voice.** A risky local step, “Ask the agent?”, the agent's questions and questions to
your agent sessions all wait for a spoken **“yes”** (or “yes do it”): short and exact, and spoken at least 1.2 s after
the question appeared, so nothing said before it (a sentence already under way, a late transcript, an earlier
answer, the half second kept before speech) can approve it. A yes that came too soon, or as “yeah” or “yes please”,
allows nothing but leaves the question up, and the panel asks for a plain “yes” again. For ten seconds, reading that
reminder aloud or saying “what?” or “why not?” leaves the same question up. “No”, Esc, or 30 s without approval is no. **The Mac's
own sound never says yes:** a paused player can leave an output open. Wrangle accepts a spoken yes in that case only
when the existing playback tap confirms silence from the question through the end of the yes. It keeps just the peak
and timing for this check. Sound, a gap, missing permission or Wrangle reading aloud means you must try again when
it is quiet. The check asks for no new permission. **Control–Option–Y** also answers yes, from 1.2 s after it appeared,
during a call too, and is taken only while a question is up (Control–Option–Command–Y if Control–Option–Y is your
`--key`).

**Speaker echo.** While listening, Wrangle asks to hear the Mac's audio so it can filter it out of the microphone.
The reference stays in memory, never goes to a recognizer or `--keep`, and stops with the session or during a call.
`wrangle voice --no-echo-filter` skips it. While permission is pending or denied, the microphone still works.
Filtering starts when audio arrives. macOS can supply silence after a refusal; even an app with its output running
can be silent, so Wrangle cannot reliably detect refusal. Check System Settings → Privacy & Security → Screen & System
Audio Recording. If the tap fails repeatedly, the panel says so once; the next session tries again.
Wrangle skips known headphone outputs, but Bluetooth speakers can echo too. To avoid losing short words over music,
it uses the unfiltered microphone for chunks with a steady repeating tone. Filtering is imperfect, especially with
speech over music, at startup or when switching devices.
A video heard through the Mac's speakers can still give
Wrangle a request, and only risky requests ask first. The silence check for a spoken “yes” does not protect other
requests. Use headphones or pause playback before starting a session. “Listening…” shows only once sound arrives;
until then the panel says “Opening microphone…”, and the shortcut cancels. macOS asks for the microphone when the app
starts, not at the first session. Someone else in the room saying “yes” while a
question is up is not ruled out. Answers from your agent sessions are only shown, not read aloud, during a session.

**A head start in the pause.** A sentence is over after about 0.8 s of quiet, as before. From the first quarter second of
it, the words so far are already transcribed and their steps worked out on this Mac (`wrangle do --dry-run`, which sends
nothing). If the quiet lasts, that is used, and only for the same words with the same app in front. If you go on
speaking, it is thrown away, as it is by “stop”, Esc, the end of the session or a call. Nothing is pressed, typed or
asked before the sentence is over, and the screen is read anew for every click. Two things can happen earlier, both
described under “Optional pi fallback”: an exactly named app, address or settings page can open (`--no-early-open` turns
that off), and with `--agent-direct` the words so far can go to a fresh agent (`--no-think-ahead`). Only with Parakeet:
Apple's recognizer gets ready for one sentence at a time.

**Saved tasks you can replay.** After something finished well, say “remember that as go to billing”. Wrangle shows
the steps on a card and saves them only after your yes; “what do you remember?” lists them, “show go to billing”
shows them, and “forget go to billing” removes them. Later, “go to billing” runs those steps without a model, through
the same guard and questions as the agent: risky steps still ask, a click must match once, and a failed press is never
repeated. An address shown in full on the card opens without asking; one with `?` or `#` still asks. After the agent
repairs a saved path, say “remember that” to save the new way. When the agent finds a button you named (“click my
avatar”) under another label on one site, it offers to remember that name for that site too. Saved steps are kept by
the app in `~/.wrangle/voice-kept.json`, signed with a key in the login keychain; a changed file is refused.

**Speech.** FluidAudio's voice detector finds where each sentence starts and ends; [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra)
(through [FluidAudio](https://github.com/FluidInference/FluidAudio), on the Neural Engine) transcribes it, with
a live guess on the panel while you speak. **The first start downloads the model, about 630 MB, once** (to
`~/Library/Application Support/FluidAudio/Models`), and the first build fetches FluidAudio from GitHub. Until the
model is ready, or if it fails to load, Apple's installed US English model is used and the panel says so.
The app holds the SHA-256 of each file of that model, from one named commit on Hugging Face. It checks them after the
download and at every start, before loading them (about half a second, in the background), and otherwise uses Apple's
model and says so. A model you already have stays if it is the same.
Parakeet listens a little harder for the names of your installed and running apps and for the command words; names
made of ordinary words (Notes, Slack, Visual Studio Code) are left out there so they can't replace what you said. Right
after “open”, “switch to” and “hide” it expects all of them, up to 150, running apps first.

While a session listens, both recognizers also expect the **names of the controls in the front window**: buttons, links,
tabs, rows, labelled groups such as a sidebar's, and the titles in the menu bar. A name with an unusual word (“Botsun
Builder”) counts wherever you say it; one of ordinary words (“Rose”, “Save”) only right after “click”, “click on” or
“click the”, so it can't replace words in other sentences. Names with a risky word (Send, Delete, Allow, Quit…) are never
expected. They are read in the background when the front app or window changes and when you start to speak, for about
150 ms and 1,500 elements at most; up to 150 names of three words and 30 characters are kept, and what was read last is
used, so neither the microphone nor a result waits for them. Chrome's pages give no names until something else has
turned their accessibility on. Apple's recognizer takes up to 50 of them, and 20 app names (unusual ones first, then by running), and uses its dictation model for that
(the plain one ignores names); a sentence that comes before it is ready is heard without them.

These names **stay in this app's memory** until the next reading or the end of the session: they are never written to
disk, a log or the trace (unless the agent or a question names one), and never leave the Mac, with one exception you can see below: when a click finds nothing,
up to four names that sound like it go to the agent with your request, which gets a picture of that window anyway.
Nothing is read in a password manager (the ones the agent may not use), and never what a field holds, a secure field,
or the text of a document or message: only what a control is called, and of a row its first text, such as who wrote.
What you say is still written where you ask for it (`--keep`, `WRANGLE_VOICE_TRACE`), also when it is such a name.

`--speech apple` uses Apple's recognizer only and loads nothing; `--no-vocabulary` turns all these names off. To
compare, `wrangle voice --speech parakeet|apple --transcribe FILE` prints what either one hears in a file, and
`--keep DIR` saves each sentence as a WAV next to a JSON of what Apple and Parakeet heard (readable only by you).
With `--dry-run`, `--heard TEXT` takes TEXT as one sentence once you press the shortcut, and ends the session; the
test build acts on it. The real app refuses it otherwise: any program could give it words to act on.

**Test build.** `wrangle voice --test-build` builds and starts a second app, “Wrangle Voice Test”, with its own folder,
build cache and bundle identifier; it never replaces the real one. Only it takes `--audio`, because a “yes” in an audio
file counts there: the real app has no such code and refuses the flag. `--audio FILE` (repeatable) feeds audio files in
place of the microphone and starts a session by itself (as does `--heard` in this build);
between files `--audio question`, `idle` or `working` waits (in silence) until a question is up (then 2 s more),
nothing runs, or something runs, and `--audio pause:SECONDS` waits that long. Only your own files that no one
else can change, read once at launch, are accepted. Files have no speaker to echo the Mac, so a “yes” in one
counts. With `WRANGLE_VOICE_TRACE=1` either app writes what it heard and did to stderr (spoken words included), and
why a step of the agent's failed. For a click it also says whether it was a press or the mouse, why the mouse, and the
milliseconds each stage took. Once the mouse takes over, that click and the steps after it share one line; steps that
start with a key or typed text have none. `WRANGLE_CLICK_TRACE=1` makes `wrangle do` print that line; it never holds a name.

**More short commands by voice.** These need no model:

| Say | |
|---|---|
| “open Atlas and go to Blue River” | opens the app, then clicks the one row, tab or chat with that name; if it can't, the agent gets the request |
| “refresh”, “reload the page” | reloads the page in a browser |
| “the other window”, “next window” | the next window of the app in front |
| “more”, “keep scrolling”, “scroll some more”, “a bit more” | the same scroll again, within ten seconds and in the same app |
| “move the mouse to the menu bar” | also the top, bottom, left, right, middle or a corner; it doesn't click |

A number can be said in words: “click show sixty-eight posts” finds “Show 68 posts”, up to 999.

**Play and pause on this Mac.** “Play” and “pause” use the player in front: a YouTube watch page, Music
or Spotify. From another window, “pause” picks the only one playing. “Play” needs just one available player.
If there’s a choice, say which: “play YouTube”, “pause Music” or “play Spotify”. A music app whose state
can’t be read won’t block “play” from another window. Neither command opens an app, changes focus or uses
the mouse. Accessibility must show an English
Play or Pause control in the Music window or Spotify’s Playback menu. While the agent works, “pause” alone
still holds the agent.

**Select, copy and paste.** Say “select all”, “select the word budget”, “select the second paragraph” (or sentence, or
word), then “copy”, “cut” or “paste”; “select the word budget and copy it” works too. `wrangle do --here` also takes
`select "Main Street"`, `select the second "budget"` and `select from "Dear" to "Yours"`. In a text field the text is
selected by accessibility and read back to check it. Elsewhere, such as on a web page, words that show on the screen
are selected with a click before them and a Shift–click after them, never on a link or a button, and checked where
the app says what is selected; when the app does not say, the request stops there if anything but a copy or another
selection comes after it (the agent always stops there and looks again). Paragraphs and sentences by number work only in a text field. When several places
read the same, nothing is selected and it says so. A copy or cut that puts nothing on the clipboard is a failure and
stops the request, so a paste after it cannot paste something older. “Paste” runs at once, except that
it asks first when the clipboard is marked secret (as password managers mark it) or a terminal is in front, and it
never pastes into a password field. Return after a paste is asked about. Only the kinds of data on the clipboard are
looked at, never what it holds. Selecting never presses on anything that can be clicked, or on a table row or cell.

**Use the browser’s own suggestions.** With Safari in front, say “focus the address bar”, “type green in the URL bar”
or “go to the address bar and just type green, G-R-E-E-N”. Spell a word on its own or right after a close match. This is a
single local command, also available with `wrangle do --front` (put the request before `--front`). It replaces only
the address field, without the clipboard, and leaves the suggestions up. Say “press enter” when ready, or end the
request with “and press enter”, “and hit enter”, “then press enter” or “and press return”. If the browser completes the
address differently, check it and press Enter yourself.
Only Safari and Safari Technology Preview are enabled. Wrangle sends Command-L, then verifies the toolbar field in
the front window before replacing any text. If verification fails, focus or selection may already have changed.
Wrangle refuses special URL schemes and never lets the agent type there.

**Sites by name.** “Open Hacker News” opens `https://news.ycombinator.com` in the default browser. Other names include
Wikipedia, YouTube, GitHub, Stack Overflow, Internet Archive and OpenStreetMap. If an app has the same name, say the
web address to open the site.

**A name heard as other words.** When a spoken “click …” is the whole request and its words are nowhere on the screen, in
a control's name neither, they are compared by sound with the names of the controls there. If exactly one is a clear
match it is clicked, with every usual check before a click, and the card says so: `Heard “rows”, clicked “Rose”`. Two
that sound alike, a weak match, a short name that does not sound the same, a name that only goes on where the other ends
(“Dana” for “Dan”), another number (“Build 5” for “build nine”), an opposite (“Unlock” for “lock”), a word that is risky
or approves something in what you said or in the name, or a window that could not be read whole are not clicked: the
request goes to the agent, or is shown as not done, with the names that come near. Nor does anything go by sound when
another window of the app has the very name, except in browsers and Electron apps and with `--mouse`, where the other
windows are not read. Known limit: names that sound the same or nearly so, such as Rose and Ross or Maria and Mario, are
not always told apart, so when only the other one is there, it may be clicked. The card says what was.

Such a control is pressed directly too, by its own name and with every check above. Before that the screen's text is read
once, as the mouse way reads it: if the words are written anywhere in the app, also where accessibility does not say so,
or if the text cannot be read, the click goes there by the mouse as before. That one look replaces the two seconds of
looking again, so words that only come up a moment later no longer win over a name that sounds like them. In any doubt
the mouse way does it all, those two seconds included.

For a spoken “open …”, an app that has the name always wins. The one exception is “Settings”, which can open the
front app’s own Settings control first. Otherwise, with no exact app, Voice looks for a control with that whole name
before trying a named site. That quick accessibility read can miss controls. If nothing matches exactly, apps and sites compete
by sound: `Heard “Hacky News”, opened “Hacker News”`. A standalone spoken “open” can bring a terminal or editor forward
by sound, without giving the agent permission to type or click there. Password stores, App Store, automation tools and
System Settings still require exact names. With no clear winner Voice can still try the words on screen. Short names
normally need the same sounds. For “open” alone, a three-letter name with four sounds can differ by one close vowel
(“dacks” for Dex). “Box” never opens Books.
A real app with an almost identical name could still be taken for one you have.

**A “click” heard as another word.** “Click Study Bible” may come out as “Collect Study Bible”. When no command begins like
that, the first word sounds like “click” (quick, lick, clique, cleric) and all the rest is exactly the whole name of the
only control that has it, that control is pressed: `Heard “Collect Study Bible”, clicked “Study Bible”`. Only the verb may
be wrong. Words that are requests of their own (select, open, close, check, pick, clear, look …) never count, nor does
anything risky in the name or in all the control says, a name on the screen with all the words you said (Quick Look), or
an answer to a question of the agent's. If it is not pressed, the request goes on as it was heard. Not with `--mouse`.

Nothing else goes by sound: not typing, quitting, closing or
selecting, no right or double click, no click that is part of a longer request, nothing that asks first, and no spoken
yes. `wrangle do` in a terminal and the agent's own clicks never do. The rules for sounds are for English.

Recognition happens on this Mac. It understands the same requests as `wrangle do`, in the front app unless you open one.
The app in front is settled while the panel shows the steps, and the request runs only if that app is still in
front; it is settled again for every sentence. A spoken yes is needed, and the question names the app, for clicks on the
words the agent asks about (Send, Delete, Reply, Publish, Place order…, listed below) and Sign Out or Log Out; for
Command–Delete and Command–Backspace; for Shift–Command–D in Mail, which sends; for Return, or a typed newline, in Messages, Slack, Teams, Mail, Outlook,
Discord, WhatsApp, Signal and Telegram; and for Command–Return anywhere but TextEdit and Notes. Everything else runs at
once, so mind what is in front: Return in a chat on a web page is not recognised. Say “stop”, press Esc, or end the session to interrupt a request; it
can't undo steps already sent. Stopping lets go of any key or button the request was holding.

**Ask your agents.** If you run named [pi](https://github.com/earendil-works/pi) sessions with pi-agent-link,
say “ask Builder what broke the build”, “tell Wrangler to run the tests”, or “ask my agents who is busy” /
“which agents are running”. The spoken name is matched against the live sessions (any case, part of the name, one
letter wrong); when none or several match, the panel says so and names them instead of guessing. Status questions
that name exactly one live session go to it too, as “What's your status?”: “what's Builder doing”, “Wrangler
status”, “check on Builder”, “how's Wrangler going”, “go to Builder and ask it for a status update”; a leading
“hey”, “ok”, “please” or “could you” before ask/tell is fine. A request that names no live agent (“check on
Safari”, “what's the status of my build”) is handled as before. Before anything is sent the panel shows
`Ask <full name>: “<exact words>”`; say “yes” (or press Control–Option–Y) to send it, or anything else (or Esc) for no. Listing needs no yes. While it waits you can keep using the app; the answer appears in the panel marked `›`,
and its first sentence or two are read aloud (Esc stops the voice; `--no-speak` turns it off). Long answers are cut,
and no answer in two minutes says so. Answers are only shown and spoken: control, bidi and zero-width characters
are removed and nothing in them is run. The message goes as from `Wrangle Voice` and says you spoke it. The relay
is `WRANGLE_AGENT_LINK`, else `pi-agent-link-relay` on PATH; without it the panel says agents are not set up.
`wrangle agents list|parse|ask` is the same from a terminal.

**Optional pi fallback.** `wrangle voice --agent` offers to ask pi only when `wrangle do` cannot parse the
request. Read the transcript and the app it names, then say “yes” (or press Control–Option–Y) to approve; anything else, Esc or 30 s is no. A question is bold,
has its Yes and No buttons below it (click them, or press their keys) and an orange dot on the icon. What the agent answers (under its name when it has one, “Builder says”) and its steps, grey with three dots, never have those,
and are gone while a question is up. `--dry-run` never starts pi.
`--agent-direct` skips that offer: a sentence of two words or more that `wrangle do` cannot parse goes to pi at once,
with what was heard on the panel and Esc to stop it. So does a request whose first click finds its words nowhere on
the screen, or in several places, before anything was sent; with `--agent` alone that still shows as not done. Risky steps are still asked about, but pi does get a picture of
the app in front, so a misheard sentence reaches the model too. Use `--agent-model M` to override pi's model. Install and configure pi
on your PATH or set `WRANGLE_PI` to its executable, then run `wrangle voice` again: the app keeps to the one found then.

With `--agent-direct`, when a pause sounds like the end of a request the local planner cannot handle, Wrangle
may send the words so far to a fresh agent. That means an unfinished sentence can reach the model. No picture
or action goes with this preview. The agent waits for the same final words and front app before any tool runs
or answer appears. A changed request discards the preview. Use `--no-think-ahead` to wait for the final words.

With Parakeet, an exactly named app, whole website address, personal link or settings page can open during a pause
while Wrangle keeps listening; a correction can leave the first app or tab open.
Use `wrangle voice --no-early-open` to disable both early opening and the shorter pause.
A plain scroll such as “scroll down”, “scroll up a bit” or “scroll to the bottom” can finish after
832 ms of quiet when the recognized words and local plan agree. Clicks still wait for the full pause. After an opening, “and write hello”
continues in that app. If the agent is needed, it gets the whole request with the opening marked done.
Model rules apply first to where you started speaking, then to the opened app. Conflicting rules stop the request.

**Choosing a voice model.** By default pi chooses. To change that or restrict where a request goes, create
`~/.wrangle/voice.json` with `chmod 600` (private to you, at most 32 KiB). Restart the session after editing.
The same file applies to `wrangle agent "REQUEST"` in a terminal. Invalid settings stop the agent. For example:

```json
{
  "agent": {
    "model": "sample/quick",
    "models": [{ "name": "Blue Jay", "model": "sample/long" }],
    "rules": [
      { "apps": ["Example Writer", "com.example.editor"], "sites": ["example.com"],
        "words": ["orchid"], "model": "sample/private" }
    ],
    "unknown_site": "sample/private"
  }
}
```

Replace these made-up names with your own. With the agent enabled, choose **AI → Blue Jay** in the menu bar or
say “use Blue Jay” or “switch to Blue Jay model”. A change starts a fresh conversation on the next request;
rules still win. **Automatic** or “use the automatic model” restores the usual choice. `models` accepts up to
nine entries with optional names; the usual and rule models appear too. The app saves its pick privately in
`~/.wrangle/voice-model`, not in the settings or the terminal agent.

The first rule matching **any** app name or bundle identifier,
site (including subdomains), or whole word wins, ignoring case. Prefer bundle identifiers: app names can
change with the system language. With any `words` rule, thinking in the pause is off: otherwise unfinished
words could go to the usual model before you say the word that would switch it.

`sites` requires `unknown_site` for a browser with no readable address, including a blank start page.
Routing recognizes the Safari, Chrome, Chromium, Firefox, Edge, Brave, Arc, Dia, Vivaldi, Opera, Orion,
Zen, DuckDuckGo, Waterfox, LibreWolf, Helium and Sidekick families, including editions and web apps
with a dot after their browser’s bundle identifier, plus Opera GX, Developer and Next and Vivaldi Snapshot.
Other browsers need an app rule. Only the top page counts:
embedded frames can show other sites, and the picture may include other windows of the same app.
Use an app rule for the entire browser if those matter. Wrangle checks each picture’s source before and after
capture and again after reading icon names. It withholds the picture and associated text if those readings
change or it cannot identify the source. On an unreadable page, `unknown_site` gets the request and
conversation, but not that page’s picture, labels or icons. Without `unknown_site` no address is needed
for a picture. A named rule can take over from `unknown_site`, not vice versa.
`--agent-model` changes only the usual choice. With no rules or model in the file, pi resolves the name as
usual. Otherwise give an exact `provider/id`. Wrangle never falls back from an explicit override. If the
file’s usual model is unavailable before acting, Wrangle announces a switch to pi’s default. A rule
sticks for the rest of the conversation, even after leaving the app or page. A conflicting rule or unavailable
required model stops the agent instead of sending the conversation elsewhere.

**Finishing an order.** On a final act, Wrangle can report a simple order itself when every step matches
your words and the Mac tool saw its effect: the named app came forward, the exact address appeared, a
carefully checked click had a visible effect, a quick link reached its exact address from a different page,
the player showed the requested state, or literal text was appended to
the focused field. An address does not prove that the page loaded. A click does not prove what the page did
with it. Scrolling, key shortcuts (including changing tabs), descriptions, writing, questions, corrections,
confirmations, repaired saved tasks and unverified or incomplete orders leave the answer to the model.

**A conversation.** One pi runs for the whole session, so a later sentence can build on an earlier one (“no, the
other one”), and the agent may ask you something in its reply: your next sentence goes straight to it as the
answer. It is told to answer nothing when a sentence was clearly not meant for it. Each sentence is still a request
of its own: the app in front is pinned again, the agent can draft what you asked for, risky steps are asked
about, and it has its own five minutes and 20 actions. An agent that crashed or ran out of time is started
again on the next sentence.

While the agent works:

- **Speak while it works.** The agent holds when you start talking. A simple command like “scroll down” can run
  locally before it continues. The agent looks again, without getting permission to reuse those words. After an
  app switch, say “continue”. Clear corrections replace the next step; stray fragments don’t cancel it.
  “Wait” or “hold on” keeps it held until your next sentence. “Stop” stops it; the session stays.
- **Using the mouse or keyboard pauses it** until you say “continue” or a request (“hmm” or “okay” does not count; input this app's own tools send does not count;
  only that you used them is noticed, never what you typed, and nothing is kept).
- **Answer its questions.** Before a risky step the panel asks, naming the app and what exactly will happen: the
  whole text it will type or the whole address it will open. A spoken yes allows **exactly that one step, once**;
  “no”, Esc or 30 s is no and the agent carries on (told not to do the same thing another way); anything else is a
  no and a correction. Time spent on questions and corrections does not count against the agent's five minutes,
  holding only up to two minutes.

**Show me, not do it.** Ask where something is or how to do something ("where is the search bar?", "circle the
Save button", "show me how to change the font") and the agent draws on the screen instead of clicking: a
hand-drawn circle, box, arrow or short label, a few numbered for steps, on text it reads on the screen or on a
point of the picture it saw (mapped to screen points, Retina included). Drawing sends no input, so it is never
asked about. The drawing is click-through, never takes the keyboard, shows on every space, and goes on your
next request, before each step the agent acts in, whenever a question is up, and 15 s after the last mark (Esc
stays yours once the agent is done). It never appears in the agent's own
pictures, which hold only the app in front, a dialog on top of the screen and the menu bar. Because the agent reads pages that may be hostile, a
drawing cannot pass for the panel: it is always below the panel's window level and kept out of its area (labels
60 points away, so no words sit beside it; a mark the panel grows over goes at once), outlines only with no filled
areas, at most five marks, no outline bigger than 480×320 points, labels only a step number or at most 24 letters,
digits and plain punctuation with no risky word (send, delete, OK…) and no control or bidi characters, placed beside
their target and never over other text on the screen. A point of the picture is the centre of its mark, and is
refused once the app has moved to another display. Only the voice app draws: the
`draw` tool and its words are offered with `--protocol` alone.

From a terminal, `wrangle agent "REQUEST" [--app NAME] [--model M]` starts immediately, without confirmation, in the
app in front (which must be NAME, if given). At a terminal it asks the same questions as `Allow? [y/N]`; when its
input is not a terminal it refuses those steps instead. `--protocol` is the voice app's line-JSON interface: out
`step`, `ask {id, question, detail}`, `draw {marks: [{shape, x, y, w, h, label}]}` (top-left screen points),
`problem {text}` (why an act step failed, for logs), `done {text}` and `failed {text}`; in `answer {id, yes}`, `say {text}`, `hold`,
`resume` and `stop`. `wrangle agent --session [--model M]` is the same for a whole voice session: in, also
`request {id, text, app}` for each sentence (`stop` ends only the current one; end of input ends the session); out,
one `done` (with `silent: true` and no text when the sentence was not for the agent) or `failed` per request, once
everything it ran has exited. Every line about a request carries its id as `request`.
The model's words travel only in `step` and `done` texts; a question's words are composed by
Wrangle from the checked step.

**The request and pictures of the front app, a dialog on top of the screen and the menu bar go to the model provider pi is configured to use.**
That can include private text, other windows of the same app and any apps the agent opens. The agent can look
and make up to 20 action requests in five minutes of its own time. Each action uses the `wrangle do` grammar.
It clicks only by text, never at a point: among several places that read the same it gives a number (`click the second
"Add to cart"`), and every check below is made on the line and control at that very place. A yes to such a click holds
only while that very button stays where it was and its row says the same, as far as that can be read (see the pointer's
section for what cannot). A click whose words come up only in the name
of something with a risky word you did not say, alone or among several, is refused and not handed on.
Wrangle checks the whole action before running any of it, then runs it one step at a time, so a question comes
before a step and never in the middle of one, and steps already done never run again after it. It checks for risky
words in click labels, and again reads the line of text a click lands on and the control under the pointer just
before the button goes down. The words: delete, remove, erase, empty, trash, discard, reset, don't save, send,
submit, post, reply, publish, repost, retweet, buy, pay, purchase, order, check out, subscribe, unsubscribe,
transfer, install, uninstall, allow, trust, authorize, shut down, restart, force quit, merge, deploy, move to bin,
force push, revoke, terminate, donate, wipe, block (user, sender, contact, caller, this, or and report), book now,
reserve now, place bid, start trial, start free trial, roll back, clear history or data, and make public or private. A generic
button (OK, Yes, Continue, Confirm, Accept, Agree, Approve, Proceed, Sure, I understand, Got it), by its label or
the OCR line where it is, is judged by its dialog: clicking it, pressing it with Space or Return, or Return when it
is the default button asks only when the nearest sheet or dialog around it (on a web page, the nearest group with a
message of its own outside its buttons and links, not the whole page) says one of those words, read by
accessibility and OCR inside it together, and asks when that dialog cannot be read: nothing but its title and
buttons, a read cut short at 300 elements, or a slow app past its time budget. A menu item (menu bar or context
menu) titled paste or auto-fill, or with the Command–V shortcut, always asks.

**Copy, cut and paste by the agent.** Command–C, –X and –V run without a question only when your own words plainly ask:
“copy”, “cut” or “paste” in the sentence or a correction (or “copy … into …”). Anything less plain (a “no” or “don't”
anywhere, or a word that only happens to be there, as in “find the cut list”) is asked about first. Text on the screen or the
model's own idea never skips that question. A cut or a paste goes only to a text field, never a password field or the browser's
address field. The agent is not given the clipboard, but it sees what was pasted in its next picture. Before a paste
only the kinds of data on the clipboard are read, never what it holds: one a password manager marked secret is asked
about first, and the yes holds for that content only. Return after a paste is asked about as after typing.

**In a terminal.** The agent can work in Terminal, Ghostty, iTerm2, kitty, Alacritty, WezTerm, Warp and a few others. It
types one line, looks, and presses Return in a step of its own. Before that Return, Wrangle takes the line apart without
running anything:

- **Ordinary commands run at once:** looking around (`ls`, `cat`, `grep`, `git status`), builds and tests (`make`,
  `npm test`, `rspec`), a script given by its file (`ruby report.rb`), `git add`, `git commit`, `git pull`, `mkdir`, and
  opening vim, Neovim, nano or view.
- **Risky ones ask**, with the whole line in the question: deleting, overwriting (`mv` and `cp` without `-n`, `>`),
  `sudo`, installs, `git push`, stopping programs, other computers, uploads, code given on the line (`ruby -e`), anything
  piped into a shell or interpreter, variables other than `$HOME` and `$PWD`, and commands inside commands.
- **An option Wrangle doesn't know to be harmless asks**, also of a program it knows: `rubocop` runs, `rubocop -A` asks.
- **A program Wrangle doesn't know asks**, unless you named it in your request. So does one run from an unusual folder.
- **A line it can't be sure of asks:** one that wasn't typed by this request at an empty prompt, that was edited with
  other keys, or that you may have touched. More text behind the line, such as a shell's grey suggestion, must be harmless
  too.
- **In vim and Neovim** it can insert text, move, and use `:w`, `:q` and `:wq`. `:!`, `:q!`, `:w!`, `:source`, `:lua` and
  other commands ask. In Claude Code, Codex, pi and Gemini, Return asks unless your last words are “send it” or the like.

Paste, Control keys other than those that clear or send the line, and menu commands of the terminal ask as well. This is
no sandbox: a build, test or script does whatever is written in it.

**Deleting what can be restored.** “Delete this note”, or “delete the garden note” with that note selected in Notes, needs
no question, as the note goes to Recently Deleted. The same goes for “delete this file” and “move this file to the
trash” in Finder. It has to be your own request, not a correction or a saved task, with exactly one item selected
that stays the same up to the press. Shared or locked notes, notes already in Recently Deleted, and files outside
your home folder, in Library or in hidden folders still ask, and so does deleting anything for good. Notes in iCloud are untested.

**Asked first** (refused when nobody can answer): a click whose label or line reads as risky, a risky control under
the pointer or with the keyboard, a generic button in a risky or unreadable dialog, Return where a dialog's
default button is risky, Return or a newline outside
TextEdit, Notes and ordinary terminal commands, a typed tab, typing something that looks like a secret you did not say, typing into a field
labelled like a card number or verification code, opening a site, path, `?` or `#` you did not say, Command–Q,
Command–Return, typing or any key that may replace text it selected or everything after Select All (Return, Tab,
Space, Delete, Control–D and the like; not moving, nor Command shortcuts), and cut or paste after Select All. The question quotes only the risky word it found (at
most 40 characters, one line), never the whole label, and shows control, bidi and zero-width characters as codes.
A question too long to show in full (the panel shows about eight lines) is refused instead. An approved step keeps
every screen check: `this-mac --allow-ask REASON` lets only a question with exactly that reason through, so a new or
different reason (another control under the pointer, a dialog that appeared) is asked again, and nothing in the
never list can be approved. The approval is bound to a digest of the step, its place in the action, the app in
front, its window title, what has the keyboard, the reasons asked about and a one-time nonce, written by
`wrangle agent` itself; nothing the model sends can make or reuse one.

**Never, with no question:** any button in a system password, permission or downloaded-app prompt, in a blocked app's
dialog, or in another process's dialog that cannot be read, password stores and password fields, code editor apps, launchers, System Settings
and the other blocked apps below, addresses other than `http(s)`, addresses with a user name, Option–Space,
Command–Space, Control–F-keys, Force Quit, any key but Escape while a menu of the Mac is open, single letter, digit or sign keys, Command–L, –T, –N,
–D, –Delete and –Backspace, Mail's archive and junk shortcuts (a yes to these would not be informed:
the question cannot show the dialog or the selection they act on), copy, cut or paste you did not ask for, a locked screen, the browser's address field, keys whose target can't be
read, and another app coming to the front. In Finder no double click, Command–O, Command–Down or Open (they open
the selected file). In more detail:

- It stays in the app that was in front when you confirmed, plus the apps and pages it opens itself. Any other app
  in front stops it.
- It may right-click what it may click, and pick from the menu that opens. An item goes without a question only when
  your own words name it (“right click Rose and close the session” names Close Session). Any other item is asked about,
  and so is a risky one even when you named it: delete, archive, quit, move to the trash, share, services, send, or Get
  Info in Finder. Open in Finder, an item that is turned off, and one that cannot be read or that the screen and
  accessibility name differently are refused. Your yes is for the menu that was open then: in another one, also one with
  the same item, it asks again. In a menu a page draws itself, the first click after the right click follows the same
  rule, but its menus cannot be told apart. An item with a submenu needs no click: macOS opens it for the mouse.
- Return and typed newlines go without a question only in TextEdit and Notes, and Return for ordinary commands in a
  terminal (above). Pages are reached with
  `open ADDRESS`, never by typing into the address bar.
- When you ask for a web lookup, it can show and open up to three short searches on Google, DuckDuckGo or Bing
  without asking. Each must share a word about the subject you named, with no links, email or apparent secrets.
  Other addresses with `?` or `#` still need your approval.
- It opens only `http(s)` addresses. Otherwise, without a question, only for the site you said: the name with its ending
  ("example.org", "example dot org"), or one of a few names alone ("github" for github.com, also GitLab, Google,
  YouTube, Wikipedia, Apple, Amazon, Reddit, BBC); no subdomain other than `www.`, and no path, unless you said it.
- Typing into a browser's address field is refused (Safari, and Chromium and Firefox by its label).
- It can compose and type a draft without asking, including after “Continue”, in documents, web forms, chats and AI
  prompts. It is told never to type because the screen tells it to. Sending is separate and still asks. Sites can
  read a draft before you send it. Detection of keys, tokens, private keys and card numbers is best effort.
  A selection reported by the field also asks before replacement. If focus changes during typing it stops.
- Before every key without Command or Control it reads what has the keyboard, and a highlighted menu item, and asks
  about a risky one; Return also reads the window's default button. Delete, Backspace and typed text go only to a
  text field; if that can't be read, it refuses. It asks Chromium and Electron apps to build their accessibility
  tree first.
- If you say “select all, delete” or “clear the whole note”, the agent can press Command–A and immediately Delete
  or Backspace without asking in an editable text field. Not in Mail, Finder or Messages, or in a list.
- Select All, or text it selected, stays marked until a click or an open, even across a key this-mac refused.
- Risky words include Repost, Retweet, Comment, Reply, Commit, Push, Run, Execute, Follow, Like, Paste and Autofill.
- It touches nothing in code editor apps, launchers such as Raycast and Alfred, password stores, System
  Settings or automation apps (Hammerspoon, Keyboard Maestro, BetterTouchTool and more), remote desktops, VMs or
  Docker, matched by name and by bundle identifier, and takes no picture of a password store.
- The Claude and ChatGPT apps can run code on the Mac, so there the agent asks before Return, before space, before a
  Send, Run, Approve or similar button, and before clicking anything you did not name. The button a click lands on is
  read too, so “tests” asks when it finds “Run tests”; a button that cannot be read, or a label on several lines, can
  still slip through. It moves around in them and types drafts without asking.
- Plain spoken commands in those two apps ask before Return, space, a single letter or digit, and a click on such a
  button. They go by the words you say: “click tests” is not asked about, even if it finds “Run tests”.

What it does **not** do: **this is not a sandbox.** A button may be only an icon, an app may report no label for what
has the keyboard, text on a page can steer the model, and a site you named can still receive what is typed into
it, including text you said yourself. No check knows what every click or shortcut will do: Command or Control
shortcuts other than those listed pass, a native pop-up menu's highlighted item is not read, the address field of a
browser not listed may not be recognised, the blocklist is not an allowlist, and Select All is tracked only through
the agent's own steps. Watch it work. These extra checks do not apply to ordinary voice commands or `wrangle do`
requests, even with `--agent` enabled, and those open an app by a localized name or an alias as before.

Allow **Microphone** for speech, **Accessibility** for control (macOS 27.3 calls it **System & App Protection Override**), and **Screen & System Audio Recording** for clicks by name
in System Settings → Privacy & Security. The app is signed with your Apple Development certificate when you have one (or `WRANGLE_SIGN_IDENTITY`), so macOS keeps these across rebuilds; without one, each rebuild asks again. See `wrangle voice --help`
for a different shortcut (it needs Control or Command and one more modifier, so that ordinary typing never starts a
session) or to transcribe an audio file without acting.

**Who else can use those permissions.** Whatever the app starts has its permissions, and any program running as you can
start the app. So the app takes no program, script or path from its command line or environment. `wrangle voice` writes
what it may run into the app before signing it: this Ruby with its own library, this gem's `lib`, `exe` and `agent`, and
three compiled tools, each with its SHA-256. The app checks its own signature and every one of those files when it
starts, and again that none has changed each time it runs something. If the contents of any differ it runs nothing and says to run
`wrangle voice` again, which builds and signs it anew; so quit it and do that after you update the gem or Ruby, or edit
a checkout. Its commands get a short list of environment variables (language, how the pointer is shown and that clicks use the mouse only), no gems, and
only macOS's own folders on PATH. pi and the agents' relay, whose code and settings Wrangle cannot vouch for, run
**without** the app's permissions, and so does the overlay that draws the pointer. pi asks `wrangle agent` for each look
or step, and that applies the limits above. What you said, the apps the agent may act in and your yes stay in
`wrangle agent` and go to the tool that clicks over a pipe, so a changed pi cannot write them. The app is signed with
the hardened runtime, which keeps injected libraries out of it.

This stops a program that uses the app as it is. **It is not a wall: a program running as you that makes an effort can
still click and type without your yes.** These ways stay open:

- **Build its own.** If `codesign` can use your certificate without asking, so can any program: it can change the gem and
  run `wrangle voice`, or sign an app of its own as this one. To close that, open Keychain Access, find the
  certificate's private key and set Access Control to confirm each use, with `codesign` off the list; every build then
  asks. An ad-hoc signature cannot be copied like this, but it changes with every build, now also after a change of the
  gem, Ruby, pi's path or the relay's, and macOS then asks for the permissions again.
- **Swap a file after the check.** The files stay yours to write. The app checks them, and only then does Ruby load
  them, over 50 ms for a command and 300 ms for the agent. A program running as you can pause that Ruby for as long as
  it likes and put its own code in. It need not wait for you either: the app runs a command when it starts, and any
  program can start it. Only doing the clicking inside the signed app, or files that you cannot write, would close this.
  The speech model has the same gap between its check and its loading.
- **Put a tool in the cache.** `wrangle voice` compiles its Mac tools once and keeps them in `~/.wrangle/bin`. One
  replaced there is sealed into the app at the next build, even when your certificate asks before each use. When it
  builds again, `wrangle voice` lists what changed since the last build, or says that it has no earlier build to compare
  with: read that. It is only a hint: the list to compare with is in the last app, which is yours to write, so a program
  that can plant a tool can also hide it.
- **Attach a debugger.** Ruby and the compiled tools do not have the hardened runtime, only the app does. With macOS's
  Developer Mode on (`DevToolsSecurity -status`), a debugger may get into them while they run.
- **Use an old copy.** An older build that you signed, with the files it was built for, still has the permissions, along
  with any mistake fixed since. Wrangle Voice 0.11.0 and earlier have another bundle identifier and run any program they
  are told to, so take their permissions back once: `tccutil reset All com.ericboehs.wrangle.voice` and
  `tccutil reset All com.ericboehs.wrangle.voice.test`. `wrangle voice` reminds you of this once; it never does it for you.
- **Speak through the agent.** pi's own settings can be changed to send your requests, and the pictures that go with
  them, elsewhere, or to ask for steps you did not mean: those that need no yes then run. Only while you use the agent.
- **Make a sound.** What the Mac plays can be heard as a request (see above); only a yes is checked for that. The small
  voice detector, which decides where a sentence starts and ends, is not checked like the speech model.
- **Start the app with other options**, such as `--agent-direct` or `--keep DIR`, and wait for you to press the
  shortcut. The test build starts sessions by itself: do not leave it with permissions.

A terminal is no different: every program you run in one has that terminal's permissions, and a `wrangle attach --app`
or `wrangle vnc` session started there takes commands from any program of yours through its socket until it ends.

`wrangle vnc session start|stop|status` keeps one RFB connection open in a detached daemon
(log at `$WRANGLE_HOME/vnc/session-<id>.log`), listening on a mode-600 Unix socket
`$WRANGLE_HOME/vnc/session-<id>.sock` under the mode-700 `vnc` directory (`id` is a short hash of
endpoint + username). While it is live, other `wrangle vnc` commands for that endpoint forward to
it over a one-line JSON protocol (`{"args":[...],"cwd":"...","env":{WRANGLE_VNC_* minus the
password}}` -> `{"stdout":"...","stderr":"...","exit":N}`), so the macOS input delay and connect
cost are paid once; requests are serialized, the framebuffer is refreshed before each command,
input delay applies once after connecting, and a dropped connection reconnects once (with the
session gap and input delay again) and retries only when no input was sent. The daemon exits after
`WRANGLE_VNC_SESSION_IDLE` seconds idle (default 600) or on `session stop`, removing the socket;
`session start` returns once the socket is ready and tolerates an already running session.
`WRANGLE_VNC_SESSION=0` disables forwarding; a stale socket is removed and the CLI runs directly.
The pi `vnc` tool starts a session automatically on the first call unless `WRANGLE_VNC_SESSION=0`
and never shows the endpoint or password to the model.

`observe` reads the framebuffer with Apple's on-device Vision OCR and numbers the text boxes in
reading order, printing one line per ref with its framebuffer-pixel box. With the optional icon
detector enabled (below), icon boxes are marked `[icon]`:

```
$ wrangle vnc ... observe --shot /tmp/obs.png
screen 1920x1080  refs 10  state 24c69e4d
  1  "0 • 2 3 4 5"  at 14,6 120x17
  2  "* Sunday 20:42 * C"  at 887,3 167x20
  5  "Update System"  at 1599,44 106x20
  7  [icon]  at 1599,86 28x28
shot /tmp/obs.png
```

Set `WRANGLE_VNC_DETECTOR` to a command to add icon and control boxes from an external detector
(Apple Vision alone misses Dock, tray and toolbar icons, window buttons and the individual macOS
menu-bar items). `observe` writes the framebuffer PNG to a mode-600 temp file (deleted after) and
runs `<command> <png>` with a 10 s timeout concurrently with Vision OCR, then parses a JSON list of
`{"bbox":[x,y,w,h],"score":float}` in pixels from stdout. If the command fails or times out,
observe prints one note to stderr and falls back to Vision-only; unset means Vision-only,
unchanged. A Vision line overlapping two or more detector boxes is split into those boxes, each
labelled with the words whose centres fall inside it (or `icon`); a line that does not is kept and
drops the detector boxes it fully contains; leftover detector boxes become `[icon]` refs, except
detector boxes with no OCR text inside that cover more than 8% of the screen (big empty panes),
which are dropped as noise. Refs keep their reading-order numbers, state and `click --ref` work the
same for both kinds. `WRANGLE_VNC_TIMING=1` prints a per-stage timing line to stderr. The repo
ships a resident detector at `vnc/detector/detect.py` (OmniParser's MIT `icon_detect_v3` weights,
run at `imgsz 1280`): client mode uses only the standard library and talks to a detached
`--serve` process over `$WRANGLE_HOME/vnc/detector.sock`, so torch and the weights load once and
warm observes stay close to Vision-only; the server exits after
`$WRANGLE_VNC_DETECTOR_IDLE` seconds (default 900) and falls back in-process if it cannot answer.
See `vnc/detector/README.md` for the uv venv setup, weight download, server details and tests.

`ground DESCRIPTION [--shot OUT.png] [--click] [--escalate auto|always|never]` asks a local
GUI-grounding vision model where an icon or control with no OCR text is (Dock icons, menu-bar
status items, toolbar buttons). It grabs the framebuffer, resizes it to 1280 px wide by default
(`WRANGLE_VNC_GROUNDER_WIDTH`, an integer 320–4096; never upscaled past the native width;
the escalation model defaults to 1600 px, `WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH`),
encodes it as a JPEG data URL, and POSTs it to an OpenAI-compatible `/chat/completions` endpoint
with the Holo localization prompt (0–1000 point grid, temperature 0, `max_tokens` 32, thinking
off, 30 s timeout). The point is parsed robustly (`(512, 230)`, `[512,230]`, `x=512 y=230`,
`{"point_2d":[512,230]}`, `click(x, y)`, `{"x":512,"y":230}`; outside 0–1000 is rejected), mapped
to framebuffer pixels, and printed as `point X,Y  (model 512,230 of 1000; width 1280;
holo-3.1-4b; 0.71 s)`.

It then asks again about the quarter of the screen each way around that point, and takes the closer answer
(`WRANGLE_VNC_GROUNDER_CLOSEUP=0` turns this off).

After that, ground runs the same OCR + optional icon detector ref building as `observe`
on the same framebuffer and checks whether the point falls inside any ref box (text or `[icon]`)
within 1% of the screen width (`RefResolver.hit` in VNCCore). `--escalate auto` (default) accepts
the first point without escalating only when it lands on a TEXT ref whose text matches the
description (`RefResolver.textMatches`/`checkEscalation`, pure and unit-tested): case-insensitive
with punctuation normalized, matching when the trimmed ref text (2+ chars) is contained in the
description, or a 3+ letter word of the ref (minus stopwords such as `the`, `and`, `button`,
`icon`, `menu`) appears as a word in the description, or a quoted string in the description
matches the ref text. It escalates when the point lands on an `[icon]` ref (nothing to check),
on no ref, or on text that does not match. With `WRANGLE_VNC_GROUNDER_ESCALATE` set, it asks that
endpoint with the same image and prompt and uses its point; the point line then reads e.g. `point
X,Y  (model 884,18 of 1000; width 1280; holo4-35b escalated: holo-3.1-4b point hit an [icon] box
(unverifiable); 0.96 s)` or `... holo-3.1-4b: point hit text ref 12 'Focus' matching the
description; ...`. `--escalate always` always asks the escalation endpoint, `never` skips it.
Without an escalation endpoint the behavior is unchanged. Ground prints the ref the final point landed on (number and text or `[icon]`) when there is
one and saves the refs to the observe state so `click --ref N` works afterwards; `--shot` (a
close-up crop about 25% of the width with a dot on the point) and `--click` (same input path and
Apple-session delay as `click`) use the final point. Settings come only from the environment:
`WRANGLE_VNC_GROUNDER` (required, base URL such as `http://127.0.0.1:8090/v1`),
`WRANGLE_VNC_GROUNDER_MODEL` (default `mlx-community/Holo-3.1-4B-4bit`), optional
`WRANGLE_VNC_GROUNDER_KEY`, `WRANGLE_VNC_GROUNDER_WIDTH`, and the escalation
`WRANGLE_VNC_GROUNDER_ESCALATE` (base URL such as `http://127.0.0.1:8091/v1`),
`WRANGLE_VNC_GROUNDER_ESCALATE_MODEL` (default `mlx-community/Holo4-35B-A3B-4bit`) and optional
`WRANGLE_VNC_GROUNDER_ESCALATE_KEY`. The model never sees the URL or key. If no point is parsed,
the model's text is printed and the command exits 4. `vnc/grounder/README.md` covers the two
mlx-vlm servers (4B on port 8090, 35B on 8091; ~4.4 GB + ~21.7 GB), `vnc/grounder/serve.sh` and
reaching them over an SSH tunnel; moving to another Mac is just changing the URLs.

The refs, framebuffer size, frame hash and timestamp are saved atomically (mode 600) under
`$WRANGLE_HOME/vnc/` (default `~/.wrangle/vnc/`), keyed by endpoint. `--match RE` filters the
printed lines (case-insensitive) while keeping the original ref numbers; `--min-confidence F`
drops lines Vision doubts (default 0.3). With `--shot`, the PNG has every box outlined and
labelled with its ref, like the Safari screenshots. `click --ref N`, `move --ref N`, `scroll --ref
N` and `drag --from-ref A --to-ref B` act on the centre of a ref from the latest observe for that
endpoint. With no state, an out-of-range ref, or a framebuffer that changed size since observe,
they refuse with "observe again" and exit 3.

The pi `vnc` tool wraps all of this: actions `observe` (text list plus annotated image),
`screenshot`, `click` (ref, x/y, or says, with button and count), `type`, `key`, `scroll` (ref or
x/y, with dy/dx), `drag` (refs or coordinates), `steps` (a list of those steps in one call, with
`says` on click steps; exit 1 is returned as a normal reply with the refs and shot) and `ground`
(description, optional `escalate`
`auto|always|never`; returns the point, the ref it landed on and the close-up image). Every input
action passes `--observe` so the fresh refs and annotated screenshot come from the post-action
frame in the same session, without a second connection; input actions pass `--brief` when the
agent gives no `match`, so replies list only changed refs and refs near the input, while an
explicit `match` is passed as `--match` on both `observe` and input actions. The guidance tells
the model to call `observe` for the full list or pass `match`, and to edit text fields in place
(cursor at the change with click or arrow keys, selecting just the span with shift+arrows) rather
than selecting all and retyping, which empties the field for a moment. It reads `WRANGLE_VNC` (endpoint, `HOST:PORT`), `WRANGLE_VNC_PASSWORD_FILE`
and the optional `WRANGLE_VNC_USERNAME` (for a macOS guest's Screen Sharing, passed as
`--username`) from the environment; the model never passes or sees them, and the tool refuses
clearly when the endpoint or password file is unset. The `ground` action is only offered when
`WRANGLE_VNC_GROUNDER` is set (otherwise it refuses with how to set it); the escalation URL, its
model/key and the width override are read from the inherited environment and never shown to the
model. Its guidelines say to use ground for icons and controls with no OCR text, that auto
escalation asks the stronger model unless the first point lands on a matching text ref (escalating
on an [icon] ref, no ref, or non-matching text), to check the close-up before clicking, then click
the reported x/y or its ref. Its
other guidelines tell the model that on a macOS guest `super`/`cmd` is Command, each input action
takes about 3 s or more, and Retina screens may be 3200x2000 so refs from `observe` are safer than
guessed coordinates. Load it with `pi -e extensions/vnc.ts` or from the package manifest.

## Running on Linux

Tried on Omarchy (Arch, Hyprland) with its own Ruby 3.4. `wrangle doctor` says what can be driven there:

```sh
wrangle doctor
wrangle atspi enable                                   # once per session, if doctor says it is off
wrangle atspi apps                                     # this desktop: no ssh, no WRANGLE_ATSPI_SSH
chromium --remote-debugging-port=9222 --user-data-dir="$HOME/.cache/wrangle-chromium" &
export WRANGLE_CDP=127.0.0.1:9222
wrangle open https://example.com                       # Chromium is the default backend there
```

Anyone on the machine who can reach that port can drive that Chromium, so it gets a profile of its own.

On Hyprland, wrangle also drives the desktop it runs on, with the tools Omarchy ships (`hyprctl`, `grim`,
`wtype`) and its own small Wayland pointer:

```sh
wrangle here windows                                   # the open windows, the front one marked
wrangle here screenshot screen.png                     # the focused monitor
wrangle here key ctrl+t                                # also: here type TEXT, here click X Y, here scroll -3
wrangle here click-text "Save"                         # the text Save on the front window
wrangle do "new tab then type hello" --app chromium    # no model
wrangle do "open files" --here
wrangle do 'click "Add one" then right click Save' --front
```

An address (`wrangle do "open 127.0.0.1:8123" --here`) counts as opened when the default browser shows a new window or
title. When neither changes, as with a page that is open already, it counts once `xdg-open` has ended well and a
window of that browser is there, and the step says that nothing changed. A failed `xdg-open`, or no browser window
within 15 seconds, is an error. Whether the page loaded is not checked.

Keys go to the window in front, so with none there they are refused. Super chords are the desktop's:
`wrangle do "press super+2" --front` switches workspaces from an empty one too, and so does `wrangle voice`, once you
say yes.

Nothing is sent while the screen is locked, and it stops when another app takes the front. `wrangle do` there does
shortcuts, typing, scrolling, opening apps by their exact name, and clicking by name (also double and right click).
A dialog the app opens itself gets the keys, but a file dialog from
the desktop portal (`xdg-desktop-portal`, as Chromium's save dialog on Omarchy) is another process, so it stops the
request there.

Clicking by name reads the text off a picture of the front window alone with [RapidOCR](https://github.com/RapidAI/RapidOCR),
an optional reader that wrangle never installs. It looks in the python named by `WRANGLE_OCR` (a path, or a name on `PATH`), else in
`~/.wrangle/ocr/venv/bin/python`; `wrangle doctor` says whether it is there. To set it up:

```sh
python3 -m venv ~/.wrangle/ocr/venv
~/.wrangle/ocr/venv/bin/pip install rapidocr onnxruntime
wrangle doctor   # starts the reader once, which fetches its models if it needs them
```

The name matches as on the Mac: a line that is the name first, else the name as whole words in a line, with a
trailing `…` ignored. A name that is there twice is refused with both places, never guessed; one that is not there
stops a `do` request at that step. The text is read once, at the picture's own size (shrunk to 1920 pixels on its
longer side), and a word inside a line is placed by the reader's own word box. Before the picture, a pointer over
the window goes to its top-left corner, so a lit button under it does not hide its text. Nothing is clicked when
the window was still moving while its picture was taken, when another app came in front, when another window
(floating or pinned) or a notification or launcher lies over the name, when the window moved or changed between
the picture and the click, or when the pixels around the name still differ a moment later (a blinking cursor is
waited out once). Without a reader that starts, a request that clicks by name is refused before anything is sent.
Places are given as pixels of `wrangle here screenshot`, as `wrangle here click X Y` takes them. The pointer stays
where it clicked, so a dialog the click opened keeps the keys.
A full stop that ends the request is not part of the name (`Click Save.`); put a name in quotes to keep one.
Omarchy's notifications and its dock are drawn on layers far larger than what they show, which let clicks through
elsewhere. For those two, wrangle compares the window's own picture with the screen once the pointer is there, and
refuses when anything is drawn within 48 (layout) pixels of the name, or when the name is along the screen edge that
brings back an auto-hidden dock. The notification layer also takes clicks in the empty part beside a narrow toast,
so a name is refused anywhere in the box around all toasts; when that layer reaches over other windows too, or over
the bare desktop, where the box cannot be worked out, a name under it is refused as long as anything shows there (or
could, over the bare desktop). Any other layer over the name (a launcher, a menu, a dialog, another notification
daemon) refuses the click wherever it draws. The comparison needs `grim` 1.5; without it these two refuse as well.
`wrangle here click X Y` checks none of this.

"Close the window" closes the window in front, as Super–W does on Omarchy. `wrangle do` does not ask first, and
neither may the app: a terminal can close with a program still running in it. Wrangle Voice asks when the window is a
terminal or the request has more steps (below). The rest of the request does not go on to the window behind it.

### Voice on Linux (Hyprland)

`wrangle voice` on Omarchy is the Mac's push-to-talk for plain requests: tap a key, speak, tap it again to send (a
recording left open is dropped after a minute), and Esc cancels. If all it heard was “hmm”, “thank you” or the like,
the panel closes without an error. It understands what `wrangle do` does here, clicking
by name included, and runs it in the window that was in front when you sent it, only if that window is still in front
(another one that comes up while your words are transcribed stops it). A click on Send, Delete, Archive, Log Out and
the like, Ctrl–Q, Alt–F4, Delete (which moves files to the trash in a file manager) and any Super chord (the desktop
takes those: a terminal, another workspace) ask first. So does "close the window" when that window is a terminal (or
does not say what app it is), which may close without asking whatever runs in it, and when the request has any other
step; on its own, in any other app, it runs at once. The panel names the app, a tap within eight seconds is yes (one
in the first half second is ignored, as meant for what came before), Esc or waiting is no. Everything else runs at
once. A request it does not understand is not sent anywhere: the agent fallback is macOS only for now, and the panel
says so.

Speech is [voxtype](https://voxtype.io) 1.3 with Parakeet Ultra (Q8_0 GGUF), on this machine. Install voxtype
(on your `PATH`, under `~/.local/opt/voxtype-*/bin`, or named by `WRANGLE_VOXTYPE`) and fetch the model with
`voxtype setup model`; `wrangle doctor` says what is missing. A release download
comes as two files, voxtype and the same name with `.gguf-worker`: keep them side by side. Wrangle runs a voxtype daemon of its own, with its
own config and runtime directory in `$XDG_RUNTIME_DIR/wrangle-voice`: no hotkey, tray, notifications, on-screen
display or history, and the words go to a file only it reads, deleted once read. It needs `XDG_RUNTIME_DIR`
(never a shared `/tmp`), and only one runs at a time. Your voxtype and its config
are never touched, and both can run at once.

```sh
wrangle voice --bind        # start in the background; binds Ctrl+Alt+Space until it quits or Hyprland restarts
wrangle voice quit          # stop it (also: wrangle voice status)
wrangle voice --dry-run     # show the steps, send nothing
```

Without `--bind` it binds nothing, and prints the line that keeps the key, for `~/.config/hypr/bindings.lua`:

```lua
o.bind("CTRL + ALT + SPACE", "Wrangle Voice", "/usr/bin/ruby /path/to/exe/wrangle voice toggle")
```

(`bind = CTRL ALT, SPACE, exec, …` in an older `hyprland.conf`; `--key CHORD` picks another key.) Ctrl+Alt+Space is
free in Omarchy's bindings. The key starts Wrangle Voice if it is not running. Wrangle never edits your Hyprland
config: Esc is bound only while it listens or asks, so it reaches your apps the rest of the time, and a key it
bound is unbound when it quits; one left bound by a Wrangle Voice that was killed is let go of at the next start.
A key someone else bound, or one Hyprland cannot say, is left alone.

The panel is a layer-shell surface of its own at the top of the screen (GTK 4 and `gtk4-layer-shell` through
Python, which Omarchy ships), in the colours of the current Omarchy theme, with a level meter while it listens. It
is never a notification, never takes the keyboard and lets clicks through, and it is off the screen while a request
reads it (clicks by name and scrolls). Its log is `~/.local/state/wrangle/voice.log`.

Not there yet: `wrangle vnc`, page screenshots and the agent pointer. They need Swift and Apple's frameworks, and
say so.

## Linux apps over AT-SPI

`wrangle atspi` reads and acts on one app of a Linux desktop through its accessibility bus: over ssh, or right
there when [wrangle runs on Linux](#running-on-linux).
Unlike VNC it needs nothing on screen: an app on a hidden workspace works the same. The guest needs
`python-gobject` and `at-spi2-core`; nothing is installed or left running there.

```sh
export WRANGLE_ATSPI_SSH="ssh vm"          # two hops work too: "ssh host ssh -p 2223 me@127.0.0.1"
wrangle atspi enable                        # turn accessibility on in the guest's session
wrangle atspi apps
wrangle atspi observe calc --match 'bold|save'
wrangle atspi press 56
wrangle atspi set-text 12 "hello"           # "-" reads the text from stdin
wrangle atspi steps --batch '[{"action":"press","ref":56},{"action":"press","name":"Amount"}]'
```

| Command | |
|---|---|
| `apps` | list apps, and windows that expose nothing |
| `enable` | turn accessibility on in the guest's session |
| `observe APP` | number what can be acted on; `--match RE`, `--all` |
| `press REF` | press it, then check that something changed |
| `set-text REF TEXT` | replace a field's text, then read it back (`TEXT -` reads stdin) |
| `steps --batch JSON` | 1–16 `press`/`set_text` steps in one ssh call, each with `ref` or `name`; stops at the first step not confirmed |

- **Refs** are the elements themselves, so one keeps its number while it lives. An action refuses
  (exit 3) when the element is gone, renamed or disabled; it never picks a similar one.
- **Every action is checked by reading the app again.** `press` needs a change in the app: a check box
  must have flipped, and a clock ticking by itself doesn't count. Cells recreated with a new path but the
  same content and place are not a change. `set-text` needs the field to read back exactly; in number boxes and
  dialog fields it also moves the focus away and back, because some apps apply a value only then. Otherwise it
  prints `NOT CONFIRMED` and exits 1; the action may still have worked, so look before repeating it.
- **Drop-downs:** press the combo box to open it (a Qt combo box may need a `wrangle vnc click` at its
  point first), then press the item. The press is confirmed only when the combo box reads back the chosen
  item. GTK4 drop-down items offer no AT-SPI press; click the item at its point over VNC.
- **Closed menus** are readable with `--all`, and an item such as `"Data > Sort Ascending"` can be pressed
  without opening anything: `wrangle atspi observe calc --all --match sort`.
- **Batches:** `steps --batch JSON` runs 1 to 16 `press` and `set_text` steps in one ssh call. Each step
  takes exactly one of `ref` (from the last observe) or `name`: a name is matched fresh when the step
  runs, whole and case-insensitive, ignoring a trailing ellipsis, and also as a closed menu path such
  as `"Data > Sort Ascending"`. If several match, the one new since just before the previous step is
  taken; otherwise the batch stops and lists them. Every step is checked like a single action, and the
  first unconfirmed, refused or stale step stops the batch. Exit 0 means all steps confirmed, 1 stopped
  at an unconfirmed step, and 3 stopped at a step refused before it was sent. The reply has one line per
  step, then `batch N of M done`, then what changed over the whole batch and the refs.
- **`at X,Y`** is where an element is on the screen, for a `wrangle vnc click` on what has no press (a
  cell, a paragraph). It is shown only while the app's workspace is.
- **In pi**, the `atspi` tool offers the same, including a `steps` action with a `steps` array, when
  `WRANGLE_ATSPI_SSH` is set.
- **Password fields** are never read or offered, and keys and tokens in any text are masked.
- **Chromium and Electron** apps must be started with `--force-renderer-accessibility`, and take no
  `set-text`. GTK4 check boxes offer no press. `observe` still lists these; use `wrangle vnc` for them.
- Set `ControlMaster` and `ControlPersist` in your ssh config to skip the login on each call (about
  0.5 s per call through two hops with it).

`script/atspi_acceptance` checks all of this on GTK3, GTK4, Qt, Chromium and Electron windows in a real
Hyprland session.

## Interactive sessions

A browser session is only useful if it survives between commands, and a shell gives you one process
per command. `wrangle open` starts a background server holding one window behind a socket in
`~/.wrangle`, so every later command drives the same page.

```
$ wrangle open "https://www.google.com/travel/flights?q=Flights+from+OKC+to+DEN" --display 1 --settle 8
page    "Oklahoma City to Denver | Google Flights"  <https://...>
state   54da85dcabb5  scroll 0/1623  1218 chars  72 actions
   13  click   button    1 passenger, change number of passengers.

$ wrangle act 13
acted   click "1 passenger, change number of passengers."
changed text -1139
  appeared    "Add adult", "Add child aged 2 to 11", "Done", "Cancel"
  gone        "Change ticket type. Round trip", "Where from? Oklahoma City OKC"
    1  click   button    Add adult
    5  click   button    Done

$ wrangle act 1
acted   click "Add adult"
  appeared    "Remove adult"

$ wrangle text --match 'adult'
Prices include required taxes + fees for 2 adults.

$ wrangle close
```

Every action answers the only question that matters next: **what moved?** `"Remove adult"` appearing
is the proof the count went 1 → 2. When nothing moves, it says so outright — `changed nothing — the
page is byte-identical` — instead of leaving you to diff two page dumps.

The numbers are refs into the last observation and they shift after every action. Acting on a stale
one is refused rather than mis-clicked. `--settle N` polls until the page stops changing instead of
sleeping a guessed interval; without it you will read half-loaded pages and believe them.

| Command | |
|---|---|
| `open <url>` / `attach <id>` | start a session; `--display N`, `--side left`, `--session NAME` |
| `observe` | look; `--match RE`, `--all`, `--settle S` |
| `act <ref>` | one action; `--text STR`, `--select-range START:END`, `--file PATH` (repeatable for a multiple upload), `--amount N` (scroll) or `--direction left|right|up|down`, `--settle S` |
| `steps --batch JSON` | 1–32 acts using refs from the same observation; `--settle S` for the final act |
| `run` | decide and act in a loop; `--goal`, `--plan`, `--execute` |
| `text` | page text; `--match RE` |
| `color` | `--ref N` for a control's CSS and screen colors, or `--region L,T,W,H` for screen colors alone |
| `screenshot` | the window with every ref drawn on its control; `--ref N` or `--region L,T,W,H` for a close-up |
| `place` | move the session's own window; `--side left\|right\|full`, `--display N` |
| `status` / `close` | |

Exit codes: `0` ok, `2` usage, `3` stale (observe and retry), `4` the session is over, `5` no
session. Add `--json` to any command for the raw reply.

`--side left|right|top|bottom|full` parks the window on half a display (or all of it), which is
usually where you want an agent's browser: big enough to render a real page, out of the way of
yours. `wrangle place --side right` moves a session's window later, but only one it opened: a window
you handed over stays where you put it. The tools' habit for a task with lookups is the page on the
left and each lookup in its own window on the right, closed as soon as it has answered; separate
windows keep a lookup's stray tab from ever touching the page the task depends on.

Every action happens in plain sight: Wrangle first raises the window it is about to act on and
brings its app to the front (only when it is not there already), so nothing is clicked or typed in a
window hidden behind yours. Reading never moves anything. Set `WRANGLE_RAISE=0` to keep windows
where they are.

`wrangle color --ref 4` reports the control's text, nearest nontransparent background, visible top
border and color-input value as hex, alongside the pixels in its unpadded box. `wrangle color
--region 0,0,0.5,0.5` samples just the top-left quarter of the window. Both show the center pixel
and up to five dominant colors (nearby shades averaged, each covering at least 2% of the area).
`--json` includes the original CSS, alpha and background depth (0 means the control itself).
Sampling happens locally after secret masking; no screenshot is uploaded.

`wrangle screenshot --ref 4` returns a close-up of that control, and `--region 0.3,0.45,0.4,0.3` one
of an area given as fractions of the window (left, top, width, height). Both are cut from the
window at full resolution and enlarged to 1200 px on the long side, for fine print, a picture or a
puzzle, without touching the browser's zoom.

Scroll actions move half a screen by default (at least 120 CSS pixels). Use `--amount N`
for 0.1–5 screens: `wrangle act 4 --amount 0.25` nudges a quarter screen, while `--amount 3`
skips ahead three screens. The ref determines whether to scroll up or down.

Start the Safari session with `WRANGLE_DRAG=1` to offer `drag` on visible cross-origin iframes
and canvases at least 160 × 120 CSS pixels. `wrangle act 3 --direction right` drags from the
centre by one third of the width (or height for up/down). The direction defaults to left;
in Ruby use `session.act(action, page, direction: "right")`. This uses the **real mouse** even
with the overlay disabled. It checks Safari is on top at the start and restores the cursor
afterwards. Use a dedicated VM for unattended runs.

To select text and press Bold in one call, use
`wrangle steps --batch '[{"ref":3,"select_range":"1:4"},{"ref":7}]'`. Each step takes a `ref`
plus optional `text`, `select_range`, `file`, `amount` or `direction`. Wrangle checks all refs before starting,
then looks again after each act and follows the original control even if its number changes.
A missing or ambiguous control or a refused act stops the batch. The report shows what finished;
completed actions are not undone. For both `act` and `steps`, if the document was replaced before
delivery, Wrangle looks again and retries once only if the same node and action kind still match.

For a panorama, try `wrangle steps --batch '[{"ref":5,"direction":"left","shot":true},{"ref":5,"direction":"right","shot":"window"}]'`.
Add `"shot":true` for a close-up of the control after settling, or `"shot":"window"` for the
whole window. Up to eight masked shots come back in order as one labelled contact sheet (a
single shot comes back unchanged), even if a later step fails. The `shot` line gives its path;
the JSON reply includes `sheet` and a zero-based `shot` index on each pictured step.

On a Safari `fill` ref, `wrangle act 3 --select-range 1:4` selects `abc` in `🙂abc!` without
replacing text. Offsets count Unicode code points from zero, end exclusive, in the input or
textarea value or the concatenated text nodes of a contenteditable editor (no added line breaks).
Empty or out-of-bounds ranges are refused. Check `selected_text` and `selected_length` (Unicode
code points) against the intended span before formatting. For password inputs, only the length is
returned alongside `selected_range`, never the text. Use the latest button ref for the next
`wrangle act 7` (e.g. Bold). Wrangle skips focusing that button so its handlers can use the editor
selection. In pi, pass `select_range: "1:4"` instead of `text`.

## Letting it decide

Stepping by hand costs a full model turn per click. Measured against a real agent driving this same
form, each turn was **5–6 seconds** — roughly fifteen times the cost of the decision itself. `wrangle
run` closes that loop in-process using [Jev](https://typesafe.ai), a typed-choice model that picks
one of the actions Wrangle already observed.

```bash
wrangle run --goal "Set the origin to OKC and the destination to DEN" \
  --literal 'where from=OKC' --literal 'where to=DEN' --execute
```

It never invents text. `--literal LABEL=VALUE` supplies it; a fill with no matching literal stops the
run and asks. Nothing touches the page without `--execute`.

### Plans

One sub-goal per leg, advancing internally when a leg reports itself done:

```bash
wrangle run --execute --min-confidence 0.4 \
  --literal 'where from=OKC' --literal 'where to=DEN' \
  --plan "Set the origin to OKC and the destination to DEN, choosing from each autocomplete list." \
  --plan "Open the Departure field, then click the day Monday, October 12, 2026." \
  --plan "Click Thursday, October 15, 2026, then click Done to confirm the dates." \
  --plan "Open the passenger selector, add a second adult, then click Done." \
  --plan "Click Search." \
  --expect 'taxes \+ fees for 2 adults'
```

```
== 1. Set the origin to OKC and the destination to DEN, choosing from each autocomplete list.
 1. did   Where from?                              (89% sure/93% target, jev 364ms, step 483ms)
      typed: "OKC"
 3. would The page moved while deciding; looked again (1)   (0% sure, step 415ms)
 4. did   Will Rogers International Airport (OKC)   (87% sure/92% target, jev 282ms, step 474ms)
...
proven  the page shows "taxes \+ fees for 2 adults"
```

That run filled the whole form through the site's own calendar and passenger UI in **29 steps and
~14 seconds of one command**, where hand-stepping the same task took ten agent turns and 129
seconds. Narrow legs beat one broad goal: a leg that names the next concrete step gets 90%+
confidence, where a whole-task goal leaves the model weighing whether it is already finished.

A leg that cannot finish ends the plan. Later legs assume the earlier ones happened, so guessing
past a failure is how a run types a date into a passenger field.

### Stored UI skills

Wrangle can reuse a short procedure without putting site recipes in the agent prompt or the gem.
Skills live in `~/.config/wrangle/skills` (`WRANGLE_SKILLS_DIR` overrides that). Each one is an
ordered plan of sub-goals for one app or host — not selectors, coordinates, prices, or a saved page.
Live state is still checked on every step, and a skill is never evidence that a slot is free or a
price is current.

`wrangle run` and `wrangle task` (including the Pi `computer` tool) look up a skill automatically.
Zero matches, or only a weak one, explore as usual. One clear app or host match is used without
another model call. Several clear matches are offered to Jev as a skill id or `none`; it cannot
invent a name. An explicit `--plan` is left alone. `--no-skill` forces explore.

After a successful run, `--teach` writes a thin skill and bumps its version if that same goal is
taught again. Re-teach when the UI drifts. Keep skills short.

```bash
wrangle open "https://example.test/reserve"
wrangle run --goal "Find a table for two at 7pm" --execute --teach
wrangle skills
wrangle run --goal "Find a table for two at 7pm" --execute
```

### When it stops

| | |
|---|---|
| `did` | acted, with how sure it was and where the time went |
| `would` | proposed only (no `--execute`) |
| `ask` | handed back — below the confidence floor, or needs a literal |
| `done` / `blocked` | the leg reported itself finished, or stuck |

Below `--min-confidence` (default `0.5`) it looks again once — a page half-rendered when the model
looked reads as ambiguity, and a second decision costs ~350ms against 5–6s for a handoff — then
hands back rather than acting. This is load-bearing: an early build executed a **5%-confidence**
target and typed the origin into Google's "Where else?" multi-city field.

Stopping gets the floor too, but `DONE` and `BLOCKED` are not symmetric. Inside a plan an uncertain
`DONE` is cheap to be wrong about — the next leg simply does the work — while an uncertain `BLOCKED`
abandons every remaining leg. So both get a second look, `DONE` then passes, and `BLOCKED` must earn
its handoff. A leg that has not acted yet goes further and confirms a `BLOCKED` however sure it is:
it started the instant the last leg ended, so it is often reading a page that is still loading, and
a half-loaded page does not read as ambiguous — it reads as definite, and reads surer on the second
look.

### Checking its own work

`DONE` is the model reporting on its own work, chosen from the same look that proposed the actions,
and it is optimistic. An Amazon plan reported success with the filter it had been asked for never
applied; a flights leg finished a passenger dialog it had not finished.

So every request carries a second question — *is this goal's outcome actually visible on the page?*
— answered independently of the one choosing actions. It costs no extra round trip, because Jev
evaluates the heads in parallel, and it has no action to gain by agreeing. A confident `no`
overrules the claim and the leg carries on working:

```
 3. would Said done, but the page does not show "In the left sidebar, click..." (76% sure)
 4. did   Apply 4 Stars & Up filter to narrow results          (98% sure/100% target)
 5. done  DONE                                                 (79% sure)
```

An unsure `no` is ignored — a verifier that is merely uncertain is noise, not evidence. And a
dispute is worth more than the claim, not final: the verifier reads one snapshot, while the actor
knows what it did. A leg that applied an Amazon filter was disputed at 80% five runs in a row,
because the only proof on the page was a single link offering to remove the filter again.

So a dispute is decisive only against a leg that has **not done anything** — the premature-`DONE`
case it was built for, where there is no work to weigh against the page's reading. A leg that acted
looks again, then is taken at its word with the doubt written into the transcript:

```
 3. done  Done, but the page does not show "...the 4 Stars & Up filter" (79% sure)
```

A whole-task check at the end of a plan was tried and dropped: asked whether a filtered, sorted list
had been achieved, it scored **lower on runs that succeeded than on runs that failed**. Absence is
much harder to see than presence, and a check that cannot tell the two apart is worse than none.

### Deciding and waiting at the same time

A decision is made about a snapshot, and the page is free to move while the model is reading it. If
it does, the guard refuses the action and the whole decision is thrown away. On Google Flights that
was about a quarter of all decisions.

The obvious answer is to wait for the page to go still *before* asking. That is what `STEADY_BUDGET`
was for, and it had never once run: the CLI always sent the key, so `fetch("steady", 0.2)` returned
the `nil` that was there and `nil.to_f` is zero. The backoff after a stale retry was multiplying
that zero by two. Nothing had waited for a page in months.

Restoring it would have cost roughly what it saved — proving a page is still takes two looks about
200ms apart, and a decision only takes ~350ms. So the looks happen **underneath** the request
instead. Jev is asked on one thread while the page is watched on another, and the watching stops at
the first pair of reads that agree. A quiet page now costs nothing to confirm, and when a decision
is rejected the fresh read is already in hand, so the retry is one request rather than a request and
a read.

That left the question of why decisions were being rejected at all, which the transcript could not
answer because every rejection said the same thing. The guard now reports which of its parts moved:

```
 4. RESTALE  The page moved while deciding; looked again   [The target is gone]
 7. RESTALE  The page moved while deciding; looked again   [The page's address changed]
```

The second one was the bug. The guard compared `location.href` byte for byte, and Google Flights
puts the whole itinerary in a `?tfs=` parameter and rewrites it on every keystroke. Comparing the
origin and path instead — a real navigation, not a query string — removed that reason entirely. A
genuine route change still shows up, three times over: the path changes, or the document does, or
the DOM is rebuilt and the element's own identity changes with it.

A fill was also being checked against the whole-page marker, which compares the title, every word of
text and every action on the page, so any price or banner arriving anywhere rejected a decision
about a search box that had not moved. Anything aimed at an element is now checked against that
element.

Measured on the flights form, against the same task and page:

| | before | after |
|---|---|---|
| wall seconds per decision | 1.04 | **0.67** |
| cost of one rejected decision | 695ms | **428ms** |
| reading the page, per decision | 120ms | **38ms** |
| rejected decisions | 27% | 25% |

The rejection *rate* barely moved, and that is the honest result: what remains is the page genuinely
changing under the decision — an autocomplete list re-rendering, a calendar day growing a price —
and re-deciding is the right response to both. What got cheaper is being wrong.

One change was tried and reverted. With the watch in place the backoff after a stale retry looked
redundant, since the page has been settling during the request anyway. Removing it took rejected
decisions from 4.3 to 7.3 per run and the run got slower, so it stayed.

What is left is mostly Jev itself: about 350ms a call, flat regardless of how much page it is sent,
and a little over half of a run.

### Backends

`--backend jxa` (default) drives the running Safari through Apple Events. `--backend mcp` uses
`safaridriver --mcp` instead: per-action latency drops from ~120ms to ~3ms, but it pays ~4s of
startup, so it only amortises past roughly 28 actions. It is also **experimental** — its automation
tab is backgrounded, and pages whose menus animate on `requestAnimationFrame` (Google's ticket-type
selector, for one) never respond to a click that works fine under JXA.

`--backend cdp --cdp ENDPOINT` (or `WRANGLE_CDP`) drives an isolated Chromium over the Chrome
DevTools Protocol. `ENDPOINT` is a Unix socket — Botsun forwards a desktop VM's Chromium onto a
`0600` socket, which is the case this exists for — or `host:port` for a Chromium started with
`--remote-debugging-port`. Nothing of yours is touched: no Safari window, no profile, no tabs you
have open. `--cdp` without `--backend cdp` is a usage error rather than a quietly ignored flag,
because an endpoint is a promise about which browser is driven.

A CDP "window" is a page target, so the operations are the ones a target has:

```bash
wrangle windows --titles --backend cdp --cdp /path/to.sock   # target ids, titles, URLs
wrangle attach TARGET_ID --backend cdp --cdp /path/to.sock   # take one over, never closed
wrangle open https://example.com --backend cdp --cdp /path/to.sock
wrangle observe                                               # unchanged
wrangle act 3 --text "Wrangle test"                           # unchanged
wrangle text                                                  # unchanged
wrangle close                                                 # only the target it opened
```

Placement flags are refused rather than ignored — a page target has no geometry to place, and
`wrangle displays` is not available under this backend. The page protocol is otherwise identical:
same `snapshot.js` and `page.js`, same request JSON, same document epoch, so `observe`, `act`,
`text`, `run`, and stored skills all work as they do against Safari. An attached target whose page
changed, or a target that vanished, ends the session exactly as a handed-over Safari window does.
That check is strict on purpose: an attached target that navigates or refreshes itself — a redirect,
a meta refresh — also loses its scope, because a target id is the only thing the endpoint can promise
and the URL it was handed at is the only page it was given.

## Use it from an AI agent

### Recommended: a planning agent plus the wrangler subagent

The fastest setup measured is the driving agent planning and a fast **wrangler** subagent doing the
GUI work with batch act (`steps`): one call carries a whole visible sequence (select, open, type,
confirm). On 11 desktop tasks in a clean VM, run twice, wrangler on Baseten DeepSeek V4.1 Flash
1214-Fast scored **21/22 with a 6.1s median per task**. Wrangle's own hybrid planner (`wrangle task
--planner openai:...`) was as accurate (11/11) at about twice the time (11.2s), so it stays the
choice for standalone `wrangle task` runs without an agent.

[`agents/wrangler.md`](agents/wrangler.md) is the pi agent file. Copy it to `~/.pi/agent/agents/`
and delegate with one concrete goal: the app or URL, what to do or find, and which consequential
operations the user explicitly approved. Forward only approvals the user actually gave for those
exact operations. Wrangler replies with one `ANSWER:` line.

If the main model fails on a provider error, pi's subagent tool retries on each `fallback:` model
in turn (foreground runs only). The first is opencode-go's DeepSeek V4.1 Flash Fast (11/11, 7.2s
median). The second is DeepSeek V4.1 Flash 1214 on Fireworks' ultrafast router (11/11, 8.0s
median; about 3× slower to its first token than Baseten, but faster at generating). That one is a
custom pi provider: add a `fireworks-nexus` entry to `~/.pi/agent/models.json` (Anthropic
messages API, base URL `https://api.fireworks.ai/inference`, key from your environment), or delete
it from the list.

### The skill and the pi tools

`skills/wrangle` is an [Agent Skill](https://agentskills.io) teaching the loop above, so an agent
drives Safari with shell commands and never writes Ruby. For [pi](https://github.com/badlogic/pi):

```bash
pi install git:github.com/ericboehs/wrangle
pi update git:github.com/ericboehs/wrangle   # later, for a newer version
```

Or point any harness at `skills/wrangle/SKILL.md`.

The package also ships `extensions/safari.ts`, a pi `safari` tool with typed actions (`windows`,
`open`, `attach`, `observe`, `act`, `text`, `screenshot`, `color`, `close`). It runs the checkout's own
`exe/wrangle` when loaded from one (or `$WRANGLE_BIN`, or `wrangle` on `PATH`), returns screenshots
as images the model can see, and parks new windows on the left half of the second monitor.
`extensions/desktop.ts` is the matching `desktop` tool for native app windows (`windows`, `attach`,
`observe`, `act`, batch `steps`, `drill`, `text`, `screenshot`, `close`).

For a VM or a Linux desktop there are two more, and they work well together: `extensions/vnc.ts` sees and
drives the whole screen, and `extensions/atspi.ts` reads and presses one Linux app's controls by name.
Each is set up through the environment, so the model never sees an address or a password:

```bash
export WRANGLE_VNC=127.0.0.1:5912 WRANGLE_VNC_PASSWORD_FILE=~/.wrangle/vnc/vm.pass
export WRANGLE_ATSPI_SSH="ssh vm"   # without it, the atspi tool is not offered
```

The tools' guidance teaches general habits rather than per-site rules: act straight from the
latest list, batch a visible sequence, handle anything time-critical on the page first and in few
calls, look up a fact in a separate session (its own window) instead of guessing, and format a run
of text with one selection. A session named in `WRANGLE_PINNED_SESSIONS` can be driven but never
closed, for a page whose state the task would lose.

## YouTube

With the YouTube watch page in front, say “skip forward 45 seconds”, “rewind a minute and a half”,
“skip to 2:30” or “start over”. Seeking keeps the video playing or paused. “Play it from the beginning”
also starts it. From another window, name the video: “skip 30 seconds on YouTube”, “skip the video to
2:30” or “restart the video”. If several videos are open, bring the one you want to the front.

The slider moves in five-second steps. Ask for at least three seconds. A skip past the end aims for
five seconds before it. A jump of more than 20 minutes is refused. Wrangle stops if the slider moves
unexpectedly and never retries a skip it couldn’t confirm.

With the watch page in front, say “mute”, “unmute”, “turn it up” or “turn it down”. From another window,
say “mute the video” or “turn down YouTube”. These change only the video’s sound, never the Mac or the
microphone. Volume changes by 20 points, 10 for “a little” and 40 for “a lot”. Turning it up while muted
restores the previous level.

The `youtube` pi tool searches by keyword and duration, reads video details and
chapters, searches timestamped captions, and grabs up to 16 labeled frames as a
contact sheet without opening a browser. It needs `yt-dlp` and `ffmpeg` on PATH
(`brew install yt-dlp ffmpeg`).

## Watching it work

Safari and local desktop sessions, and requests on this Mac (`wrangle do`, `wrangle voice` and its agent), start a
click-through overlay by default. Its blue arrow jumps to each control without moving your cursor or delaying
actions. With `WRANGLE_POINTER_MS=350` it glides there instead, which is easier to follow in a recording; then
`wrangle do` and voice, when a click uses your cursor, wait for the glide first. The overlay starts in the background, so
the first few actions may not appear while Swift compiles it. Each point comes from the chosen ref's own frame, never from a model. For Safari scrolls the arrow moves to the viewport centre,
an animated mouse shows the direction and Wrangle waits for smooth scrolling to settle before
observing again. Disabling the pointer keeps scrolling instant.

A request on this Mac borrows your mouse for its clicks and scrolls. When it ends, or is stopped, the mouse goes back to
where you left it: once, not between its steps, and for the voice agent at the end of the whole request. That is done
without a mouse event, so it closes no menu. If you moved the mouse meanwhile, it stays where you have it. While the
blue pointer shows, the macOS cursor is hidden; it is back as soon as you move the mouse, when the blue pointer fades or
at the end, also if wrangle is killed (then the mouse may stay at the click). It can show for an instant when a menu
opens. macOS has no public way to hide the cursor from the background; where the one used here is missing, the cursor
stays visible. With `WRANGLE_SHOW_POINTER=0`, `WRANGLE_POINTER_WARP=1` or no overlay running it is never hidden, but the
mouse still goes back.

Requests on this Mac show keys as a menu writes them (`⌘T`, `⏎ Return`) and typed text up to its first Tab or Return.
Where the field with the keyboard is a password's, is named like one, or cannot be read (some web and Electron apps),
the caption is only a character count. The overlay is never in the pictures the agent or the text reader gets.

If what is under the pointer is seen to change before the click, or the words are no longer where they were read, nothing
is clicked, with the pointer off too. Where several places say the words, all text level with the button must stay the
same, but for common punctuation and a time that the mouse shows or hides. On the careful path the last look is right before the button goes
down (the first press of a double click). It cannot see a list that moves in the few hundredths of a second after it, or
in up to about half a second when something level with the button keeps moving, such as a progress bar. Nor can it tell
apart rows that differ only in a picture, in punctuation such as the minus of -5 or a bullet, in a time that one of them
lacks, or in text not level with the button, where accessibility does not either. Beside the only button of its kind, a
change of only numbers or symbols, or to text that holds the old one (Ann to Joanna), counts as the same row.

| Setting | What it shows |
|---|---|
| `WRANGLE_SHOW_POINTER=0` | disable the pointer, ripples and captions |
| `WRANGLE_POINTER_MS=350` | glide to each control for that many milliseconds instead of jumping there (default 0) |
| `WRANGLE_POINTER_WAIT=1` | wait for each glide before acting (useful for recordings; `wrangle do` and voice clicks always wait) |
| `WRANGLE_POINTER_WARP=1` | move the real cursor instead of the blue arrow |
| `WRANGLE_OVERLAY_AUTOSTART=0` | only use an already running overlay |
| `WRANGLE_OVERLAY_IDLE` | seconds without FIFO lines before the overlay quits (default 900; 0 keeps it running) |
| `WRANGLE_DIRECT_PRESS=0` | `wrangle do` and voice click with the mouse only, never by accessibility, and read the whole screen first |
| overlay (`lib/wrangle/macos/overlay.swift`) | a ripple for each click and a caption for keys and typed text; a secret field shows only a character count |
| `WRANGLE_OVERLAY_CURSOR=1` | the overlay draws the arrow itself, for a VM window that shows the host's cursor instead of the guest's |

The overlay reads lines from a FIFO in the per-user temp directory (opened `O_NOFOLLOW`, written
only when it is a FIFO owned by this user). Besides `click` and `keys`, it takes `rest` (the blue pointer goes now),
`press X Y` (a press without the mouse: a ripple, gone after a second),
`scroll up|down` (an animated wheel and chevrons beside the pointer) and `hud A || B || C` (a panel in the top-right
corner that stays until the next `hud` line), which the bench uses for its on-screen stats.

## Benchmark

`bench/run.rb` runs 20 small tasks (plus an optional Password Game) across Safari, Finder, Notes, Slack drafts and System Settings,
each checked against real state (the fixture site's request log, the filesystem, window titles, the
accessibility tree), never against what the agent claims.

```
ruby bench/run.rb --runner stepper --vm wrangle-bench --model baseten/deepseek-ai/DeepSeek-V4.1-Flash-1214-Fast
ruby bench/run.rb --runner jev --skip-surface desktop          # Wrangle's own loop, Jev deciding
ruby bench/run.rb --runner stepper --vm VM --only password-game --record
ruby bench/run.rb --runner stepper --vm wrangle-bench --only password-game --record --learn 3
```

`stepper` is pi driving the `safari` and `desktop` tools (the wrangler setup); `jev` is Wrangle's
own loop; a `hybrid-` prefix adds the planner. `--vm` runs in a disposable Tart VM (reset between
tasks), `--record` saves each task's screen with the pointer, ripples and captions to
`bench/results/videos/`, and `--task-timeout` caps each task. For the VNC bench VM, boot it with
the repo shared and wait for the guest console with
`script/tart_vm up --dir /Users/ericboehs/Code/github.com/ericboehs/wrangle` (the bench guest reads
the main checkout's `lib/` through `/Volumes/My Shared Files/wrangle`).

`--learn N` repeats each VM stepper task N times with a fresh setup and a shared TextEdit
notes document. Notes start empty for each task. The agent can use what earlier attempts showed
it and update the notes before stopping. The report keeps every attempt under `attempts` and
uses the best result for the task. Notes are saved to `bench/results/notes/<id>-attempt<N>.txt`
(overwritten on the next run); `--record` saves a separate video for each attempt.

### Quick suite

`--suite quick` runs six [OSWorld](https://github.com/xlang-ai/OSWorld) office tasks (Calc, Writer and
Impress) on the Omarchy VM, in about five minutes. Each starts from the same file in the same window and
is scored by OSWorld's own checker, which compares the saved document with a reference, so whatever
differs between two runs is the agent.

```sh
bench/osworld/setup      # once: OSWorld at a pinned revision, its checkers (about 1 GB), the task files
ruby bench/run.rb --suite quick --model baseten/deepseek-ai/DeepSeek-V4.1-Flash-1214-Fast
ruby bench/run.rb --suite quick --tools vnc,atspi --repeat 3 --model MODEL
ruby bench/run.rb --compare NEW.json,NEW2.json --against OLD.json,OLD2.json
```

`--record` also films the run: the guest's screen beside the task, a clock, each action in plain words and
the score, drawn afterwards so it cannot affect the run. The video goes to `bench/results/videos/`; its
raw frames stay beside it (about 200 MB a minute) and can be deleted.

It ends with each task beside the last run made with the same model and tools: passes, median time and
calls. One agent varies a lot between runs, so a time counts as changed only from 25% (and 8 s); pool a few
runs with `--repeat` before believing a small difference.

The optional `password-game` task plays [The Password Game](https://neal.fun/password-game/) with
only the goal and general guidance (look facts up in another session, never reload the game tab),
scored by the highest rule reached. On 2026-12-20 the stepper on DeepSeek V4.1 Flash reached
**rule 24** in 7.6 minutes, ending when Paul was overfed. For comparison, `bench/password_game.rb`
is a game-specific harness (hand-written bolding, Street View panning, an expert model for chess)
on the same model, which reached rule 18 in 15 minutes: the general agent, which looks things up
and edits in small steps, did better than the hand-coded tricks.


Fair-play runs never look the game up. `--assisted` (implied by `--learn`) lets the agent look up a
rule it has been stuck on for five tries or three minutes, the game included, and the result line
names those rules ("assisted at rule 21"), so assisted scores are never read as fair-play ones.

## How it works

One `osascript -l JavaScript` process stays alive for the session and speaks newline-delimited JSON
over a pipe. Spawning it costs ~56 ms; talking to one that already exists costs ~0.3 ms.

Three pieces of JavaScript do the actual work. `bridge.js` runs in JXA and owns the Safari objects,
scope checks, and window lifecycle. `page.js` and `snapshot.js` run in the page: one installs the
document epoch and executes guarded actions, the other builds the observation.

Page requests are JSON, passed as a **single argument** to a fixed function that was installed at
startup:

```js
(pageScript)({"op":"act","action":{...},"nonce":"..."}, () => (snapshotScript))
```

Nothing a caller supplies is ever interpolated into the program's structure.

One honest caveat: actions are dispatched as synthetic DOM events. They are not OS-level trusted
input, and a page that checks `event.isTrusted` will know the difference.

## Limitations

- Wrangle runs on macOS, and in part on Linux (`wrangle atspi`, `wrangle here`, `--backend cdp`, and `wrangle vnc`
  where Swift is installed). The rest of this list is about Safari windows; `--backend cdp`, `wrangle vnc`
  and `wrangle atspi` reach other browsers and systems.
- `wrangle atspi` is tested only on Omarchy (Hyprland). On another Linux desktop, reading, pressing and
  setting text should work, without window titles, workspaces or screen points. Chromium and Electron must
  be started with `--force-renderer-accessibility`.
- No navigation API — to visit a different URL, open another window.
- No credential entry, no arbitrary JavaScript from the caller. File uploads are limited to the
  explicit, checked paths described under Acting.
- Cross-origin frames and closed shadow roots cannot be observed.
- Hover fires pointer events; a menu that opens only on CSS `:hover` will not open.
- A popup opened with `window.open` still opens a new window, which ends the session.
- Only one Safari process may be running.
- Observed (on-screen) page text is capped at 6000 characters, a whole-page read at 1,000,000
  (paged); fill text at 2000.
- Requires *Allow JavaScript from Apple Events*, which is a real privilege. Grant it deliberately.

## Development

No bundle, no compiler, no native extensions:

```
rake          # test + node --check on the JavaScript (+ rubocop if installed)
rake test
```

RuboCop is optional and commented out of the `Gemfile`, because it wants a native `json` build and a
checkout should not need a working compiler.

The suite runs against a fake bridge subprocess that speaks the real protocol, so it exercises the
transport, the scope rules, and all four delivery-resolution outcomes without touching a browser.
Jev's client runs against a real HTTP server on a real socket for the same reason: everything worth
checking there — a 429 that has to be retried, a connection that opens and then says nothing — is a
property of the transport, not of a stub.

```
COVERAGE=1 rake test                      # per-file lines and branches
COVERAGE=1 COVERAGE_DETAIL=1 rake test    # and which ones are missing
script/macos_accept --list                # macOS compatibility profiles, no app access
script/macos_accept finder --runs 5       # read-only exact-window probes
script/tart_vm status                     # sanitized disposable-VM lifecycle state
script/tart_vm preflight                  # reject active/persisted Setup Assistant state
script/tart_vm up --dir PATH              # boot wrangle-bench headless with the repo shared, wait for console
wrangle tart-observe --vm VM --app APP    # exact read-only guest application observation
wrangle attach --vm VM --app APP          # read-only guest observe/drill/inspect session
```

CI runs on Linux, where the few tests that need Swift skip; a separate macOS workflow runs those, the whole
Ruby suite and the VNC client's Swift tests.

Coverage is measured with Ruby's own `Coverage` module rather than a gem: adding a dependency to
check that Wrangle has none would be a strange way to keep the claim. CI enforces 90% of lines
(`COVERAGE_FLOOR`) and 85% of branches (`COVERAGE_BRANCH_FLOOR`). Branches get a floor of their own
because line coverage says very little about a codebase whose main job is refusing things — a guard
runs on every happy path and never once refuses.

## License

MIT. `lib/wrangle/js/snapshot.js` is vendored from
[browser-use/jev-ultrafast](https://github.com/browser-use/jev-ultrafast) and used under the MIT
License, Copyright (c) 2026 Browser Use. See [LICENSE.txt](LICENSE.txt).
