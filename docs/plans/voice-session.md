# Voice sessions, and "Hey Wrangle"

Status: steps 1–3 built on the Mac (branch feat/voice-session); step 4 ("Hey Wrangle") not built. The Omarchy
app follows.

As built, differing from this plan:

- Esc on a question is a no, as planned; "stop" on a question is a no and stops the action.
- A sentence begun before a question appeared is neither a yes nor a no for it. "Stop" always is a no and a stop.
- On the agent's question, a sentence that is not yes or no is a no and a correction.
- "Ask the agent?" is still asked for every sentence with `--agent`, unless the agent's last reply asked a question:
  then the next sentence goes straight to it.
- Answers from agent sessions are shown but not read aloud during a session (they would reach the microphone).
- Audio files (`--audio`) count as free of the Mac's own sound, so a "yes" in one is accepted. Only the separate test
  build (`wrangle voice --test-build`) takes them, or starts a session by itself.
- A yes begun too soon, or not just "yes", is neither yes nor no: the question stays and asks for "yes" again.
- "Stopped" is said once the tool has exited. The agent's tool leads its own process group; a stop goes to that group.
- Reasons to hold the agent (a call, the user's mouse or keyboard, speech) are kept apart; it goes on when none is left.
- During a call no sound reaches the voice detector, so only ⌃⌥Space, Esc and ⌃⌥Y (on a question) work. A process with input running but
  no input device (Rogue Amoeba's arkaudiod) is no call.
- One sentence said during a local command waits and runs next.
- Local plans ask for the agent guard's click words, Return in chat and mail apps, and ⌘Return outside TextEdit/Notes.
- Mouse or keyboard pauses only the agent; a local command runs in one go.
- Replies and results show in a card of their own below the HUD, never in it; questions stay in the HUD.
- "Copy", "cut" and "paste" are the only single words that count as requests.

## What it feels like

Tap ⌃⌥Space once. A session starts: the mic stays open, each sentence is acted on when you stop talking, and
replies appear as text under the HUD. Nothing needs "sending". Tap ⌃⌥Space again and everything stops: actions,
the agent and the mic.

"Hey Wrangle" (off by default) is a second way into the same session, not a second mode.

```
idle ── ⌃⌥Space, or "Hey Wrangle …" ──▶ session: listening ◀──────────────┐
                                          │ 0.8 s of quiet                 │
                                          ▼                                │
                                   local command ── done ──────────────────┤
                                          │ no match                       │
                                          ▼                                │
                                   agent (keeps the conversation) ─ reply ─┘
idle ◀── ⌃⌥Space, "stop listening", or 2 quiet minutes ── from anywhere
```

## Controls

| While in a session | Does |
|---|---|
| Talking while it acts | It holds at the next step; what you said is a correction |
| "Stop", or Esc while it acts | Stops that action; the session stays |
| Esc on a question | No |
| ⌃⌥Y on a question | Yes, from 1.2 s after it appeared |
| ⌃⌥Space | Ends the session and stops everything |
| Moving the mouse or typing | The agent pauses until you say something |

Esc is taken only while something is running or a question is up, so it stays yours in other apps.

## Risky steps

Only the really risky ones still ask (send, delete, buy). Since the hotkey now means "stop", the yes is **spoken**:

- only a short, exact "yes" / "yes do it", starting at least 1.2 s after the question appeared;
- it counts only if no process had its sound output running from the question until the yes ended, so a video cannot
  answer; otherwise the panel says so and the question is put again. (The plan was `setVoiceProcessingEnabled`; it ties
  the mic to the output device and took 8.5 s to open with USB audio.)
- ⌃⌥Y is the yes by key, held only while a question is up;
- one yes covers one checked step, as now; 30 s without one is a no.

Left over: someone else in the room saying "yes" while a question is up. Alternative, if that is not good enough:
a clickable button on the HUD.

## Not acting on talk that wasn't for it

- Another app using the mic (a call) pauses the session and says so.
- The agent is told to answer nothing when a sentence is clearly not meant for it.
- The session ends after 2 minutes with nothing said.
- The mic indicator and a "Listening" HUD stay up the whole time.

Privacy: speech is turned into text on the Mac. In a session, a sentence no local command matches goes to the
agent's model, including talk that wasn't meant for it. That is the cost of not pressing send.

## "Hey Wrangle"

- Menu bar item "Listen for Hey Wrangle", off by default, remembered.
- A voice detector runs all the time; Parakeet transcribes only when someone speaks, on the Mac.
- A sentence must **start** with "hey wrangle" (with likely mishearings: "rangle", "wrangel", "wrangler").
  Anything else is dropped at once: not shown, not kept, not sent anywhere.
- "Hey Wrangle, open Safari" starts a session and runs "open Safari" as its first sentence.

## How to build it

| Step | Work | Done when |
|---|---|---|
| 1. Session ✓ | Hotkey toggles; continuous mic; end of sentence from FluidAudio's `VadManager` (already a dependency); local commands run without sending | Several commands in a row by voice in the test VM; hotkey stops a running one |
| 2. Conversation ✓ | Keep one `pi --mode rpc` process for the session and send each sentence to it; re-pin the front app per sentence; new prompt (it can now ask and be answered); replies under the HUD | "No, the other one" works |
| 3. Safety ✓ | Spoken yes, speaking to hold and correct, call pause, idle end, mouse/keyboard pause | Recorded "yes" from a video is ignored; risky step waits |
| 4. Hey Wrangle | Wake phrase on top of 1–3 | An hour of podcast audio starts nothing |

Testing: the app takes audio files in place of the mic so sentence endings and the wake phrase can be tested
without speaking; screen actions only in the VM. Security review before it is turned on by default.

## To check early

- How long the microphone takes to open without voice processing (`WRANGLE_VOICE_TRACE=1` says), and which apps keep
  an output open in silence, which blocks the spoken yes. CoreAudio's notifications for a process's output did not
  arrive in a trial on macOS 27.3, so it is polled (about 0.13 s a look with 43 processes).
- How often the Mac's own speakers are taken for a request, now that the microphone hears them.
- Finding which other process is using the mic (CoreAudio process objects). Built; try it with a real call.
- AirPods connecting and leaving mid-session, and a recorded "yes" on built-in speakers, HDMI and AirPods.
- How well Parakeet hears "Wrangle" at the start of a sentence; pick another phrase if it is poor.
- Whether 0.8 s of quiet cuts off natural pauses.
