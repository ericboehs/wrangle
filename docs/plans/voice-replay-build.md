# Replay: how it is built

Eric's choices (Dec 27, 2026): stages 1 to 3 together; saved only when he says so; an address he approved on the card opens
without a question. The plan and its rules: `voice-replay.md`.

## Shape

- A replay is a request in the running `wrangle agent --session` (AgentSession), carried out without pi. It starts the same
  tool through the same broker, with an AgentRun of its own. Hold, resume, say, stop, ask/answer, pins, the never-twice
  rule and time limits therefore work as for the agent.
- The app (Swift) keeps the routines and names, signs them, and hands one over in the request line. Ruby never reads or
  writes them on disk.
- Ruby alone decides what may be saved and how it reads (`wrangle replay-check`). Swift alone shows the card, takes the yes
  and stores.

## Wire format

RAN, one entry for each step that succeeded, in order:

    {"step": {the step hash of Instant}, "app": "Safari", "bundle": "com.apple.Safari", "site": "github.com",
     "said": true, "changed": true}

- `app`, `bundle`: where the step acted. `site`: the host the front page had just before the step, "" outside browsers or
  when unknown. For an `open` step `site` is "".
- `said`: for `type` steps, whether the typed words are the user's own (AgentGuard#said?). true for other steps.
- `changed`: false when the tool said nothing on the screen changed.

END: `{"app": .., "bundle": .., "site": ..}` as it is after the last step.

ROUTINE:

    {"name": "go to billing", "request": "Open GitHub billing", "steps": [{"step":..,"app":..,"bundle":..,"site":..}],
     "end": END}

### Session (app to Ruby, one JSON object a line)

- New: `{"type":"replay","id":7,"name":"go to billing","app":"Notes","routine":ROUTINE}`. `app` is the app in front.
  With no agent turned on in the app, `"agent":false` is sent; the replay still runs, but never starts pi or hands over to it.

### Session (Ruby to app)

- `done` gains `ran` and `end` when steps succeeded: `{"type":"done","request":7,"text":"..","ran":[..],"end":{..}}`.
  They are left out when the user said no in that request, or when a replay could not confirm its end.
- A replay sends `step` lines (`"Replay: open github.com/settings/billing"`), `ask` as for the agent, then `done` with
  `"replayed":true`, or `failed`. When the agent finished it: `done` with `"repaired":true` and the full `ran` (the steps
  the replay did, then the agent's).

### `wrangle replay-check` (stdin one JSON object, stdout one JSON object, exit 0)

In: `{"name":"go to billing","request":"..","ran":[RAN..],"end":END}`.
Out: `{"routine":ROUTINE,"card":["Open https://github.com/settings/billing"],"left_out":["the text the agent wrote"]}`
or `{"error":"one sentence for the user"}`. Each card line goes through `AgentGuard.visible`; it adds "in APP" or
"on SITE" when that changes from the line before, and a last "Ends ..." line when the end is elsewhere. Only left/right
clicks, one or two of them, and waits up to 2 s may be saved; a browser step needs a site.

### `wrangle-vnc this-mac --front-site`

Prints the host of the page in the front browser window, lower case, "" when there is none; always exit 0 unless the front
app cannot be told. Only the host: never the path, query or title. Only for known browsers. The outermost web area of the
focused window, never a frame's.

- `--require-site HOST`: compares the front page's host before the final checks of a press or key (mouse, Accessibility
  press, key, choose, wheel, select, player press); typing checks before the first character, before Return or Tab, and
  otherwise at most every 0.25 s, ahead of the front and focus checks. If it differs or cannot be read, exits 5 with "the
  page is not on HOST any more; nothing was clicked"; if input was already sent in that step, without the "; nothing was
  clicked". Replay steps with a site and saved button names pass it.
- `--tell-site`: prints one line `site HOST` (empty when unknown) as the first line, read once at the start of the step
  before anything is looked at or pressed; AgentRecord takes only that first line and removes it from what pi sees.

## What may be saved (Ruby, `ReplaySteps`)

1. Actions: open (app or http/https address), key, choose, click, wheel, select, type. Anything else is an error that names it.
2. `changed: false` steps are left out (except open), and so is an `open` that repeats the one before it.
3. An `open` with an address makes earlier steps in the same browser unnecessary: those directly before it, in that browser,
   are dropped. Steps in other apps stay.
4. A `type` step whose words are not the user's (`said: false`) is left out, with everything after it. `left_out` says so.
   Said text that `AgentGuard#sensitive?` flags, an address with a user name, and an address whose query is sensitive: error.
5. A click with a `number`, a click by position, or a right click whose menu item is not the next step: error ("Step 2 counts
   places on the page, which can change").
6. When the first step is not an `open`, one for its app goes in front.
7. 1 to 12 steps. Unknown fields are dropped, by an explicit list for each action.
8. Name: 2 to 6 words, at most 40 characters, letters, digits, spaces, apostrophes. Not a phrase Wrangle already carries out:
   ask Instant; "not understood" is fine, and so is opening an app of which none is installed ("go to billing").
   Not a DeviceRequest. Swift refuses the session's own words (yes, no, stop, continue ..).

## Running (Ruby, `AgentReplay`, part of AgentSession)

- One tool run for each step, verb `replay-step` with the step as JSON. Only AgentSession may start that verb; pi's list of verbs
  (`AgentBroker::VERBS`) stays look, act, draw.
- `AgentGuard#checked_steps(steps)` does what `checked` does, without parsing. Every refusal and question stays.
- `AgentRun#said` is the spoken name only. The saved request is never treated as said.
- `AgentRun#granted`: the exact addresses in the routine without `?` or `#`. `check_site` does not ask about these. Cleared when
  the agent takes over.
- Before each step (not `open`): the front app must be the saved one and, where a site was saved, the front site must equal it
  ("www." ignored). After an open or a click this may take time: poll up to 8 s.
- Exit 7 (nothing on the screen says it; nothing was clicked): try again within the same 8 s, then it does not fit.
- A replayed click may take the way of a said click (`--said`), since its name was approved on the card.
- After the last step, the front app and site must equal END within 8 s. If not, `done` says what it could not confirm.

### When a step does not fit

- The agent takes over only when surely nothing was pressed: exit 7, exit 5, another app or site, an app that is not there.
- pi gets: the name, the saved request, the saved steps as data, which are done ("do not do again"), and why the next did
  not fit. The app shows a step line "The way has changed, so the agent goes on".
- It never takes over after exit 9, a killed tool, a no, a stop, a guard refusal or any other failure: the replay ends there and says so.

## App (Swift)

- `Replay.swift` (VoiceCore, tested): phrases, names, matching. A name matches only as the whole sentence, after the usual
  clean-up of case, punctuation, "please" and lead-ins. Phrases: "remember that/this as NAME", "remember that/this", "what do
  you remember", "show NAME" / "forget NAME" (only when NAME is saved; otherwise the sentence goes its usual way), and
  "forget everything". Show/forget also work for button names, across all sites with those words; the list says where each
  button name counts.
- `Kept.swift` (VoiceCore, tested): the file `~/.wrangle/voice-kept.json` (0600, written whole, then renamed) with an
  HMAC-SHA256 over its exact contents, at most 100 entries. The key comes from a protocol `KeptKey`; the real one is a random 32
  bytes in the login keychain, made and read by the app with `SecKeychainSetUserInteractionAllowed(false)`, so no
  prompt ever shows. A key that cannot be read without a prompt counts as a wrong one. A file that does not match is refused:
  "The saved steps cannot be trusted, so they are not used: the keychain is locked, or something else changed them." It is never overwritten without a yes. "Forget
  everything" asks "Forget everything saved?" and only a yes moves the file aside to `voice-kept.json.old`, starting empty;
  this works also when the file is refused.
- What "that" is: the last request that finished well, by the agent (`ran`) or by Wrangle itself (its Plan's batch as RAN). It is
  gone after the session, a failure, or a newer request.
- "Remember that as NAME" runs `replay-check`, then puts one yes/no question with the card's lines, what is left out and, for
  addresses, "opens without asking". Too long to show whole: refused.
- A saved name wins over the local plan and over the agent. It runs through `startAgent`'s way (session.delegate, agentStarted),
  so mouse use, speech, Escape and stop hold or end it as they do the agent.
- After `repaired`: the message ends "Say “remember that” to save the new way." Then "remember that" replaces that entry, with
  the card and a yes.

### Names for buttons (stage 3)

- When a click he asked for was not found, went to the agent, and the agent did exactly one successful, unnumbered, left
  click with another name, the message ends "Say “remember that” and “my avatar” will work here at once."
- "Remember that" then saves {words, label, bundle, site} after one yes. Never without a site in a browser.
- On "click my avatar" with an entry for the front app and site (`--front-site`), the click goes to the saved name first,
  through the ordinary plan with all its checks and questions. Not found: the sentence goes its usual way.
- A label that says anything risky (Risk) is still asked about every time.
