# Do it once, then replay it

Plan, Dec 27, 2026. Nothing is built yet.

## In short

After the agent has done something, you say "Remember that as go to billing". From then on "Go to billing" runs the
saved steps directly, without a model. Every step is still checked, and anything risky still asks.

## What your own sessions say (Dec 24 to 26)

| | |
|---|---|
| Requests that went to the agent | 92 |
| of those, with two or more actions | 34, taking about 19 s in the middle case |
| with three or more actions | 16 |
| Long tasks repeated word for word | almost none |

So recording everything and hoping for repeats would have saved little. What did come back:

- **A place you want to get to.** "Go to billing" failed three times (no app has that name). Later the agent got there
  in 36 s, with one question.
- **Your own name for a button.** "Click my avatar" went to the agent on three occasions, 6 to 10 s of agent work each
  time, to find the button GitHub calls "Open user navigation menu".
- **The same start with new content.** Open Notes, new note, write something different. The writing needs the model.

That is why you name what is worth keeping, and nothing is recorded for replay by itself.

## What you say

| Say | What happens |
|---|---|
| Remember that as go to billing | A card shows the steps of the last finished request. Yes saves them |
| Go to billing | Runs them |
| What do you remember? | Lists the names |
| Show go to billing / Forget go to billing | Shows the steps / removes them |

"Save that as ..." is left alone: in TextEdit it means saving the file.

A name counts only as the whole sentence. It wins over a guess such as "go to an app called billing", but it cannot be
the name of an installed app, a built-in command, or yes, no, stop and the like.

## What is saved

- Steps in the words Wrangle already uses: open an app or address, go to a tab, choose from a menu, click a name,
  scroll, the few keys the agent may press.
- For each step the app and, in a browser, the site it belongs to. For the last one, what showed that it worked.
- Never positions on the screen, pictures, a yes you gave, or passwords and codes.
- Typed text only if you said those very words yourself. Text the agent wrote is left out; stage 4 is for that.
- Failed attempts and detours are dropped. If what remains is not a clean path, Wrangle says so and saves nothing.

## The rules while it runs

1. A replay may do only what the agent may do, through the same guard (`AgentGuard`, `AgentTool`).
2. Sending, deleting, buying, posting and the like ask every time. A saved yes does not exist.
3. A click needs exactly one match, in the saved app and on the saved site. None or several: it stops.
4. A press that may have happened is never repeated, and never handed to the agent to try again (exit 9).
5. Speaking, or using the mouse or keyboard, holds it, as it holds the agent now.
6. It says "done" only when the end looks as it did when saved. Otherwise it says what it could not confirm.
7. Mac only. The iPhone comes after its gestures are proven.

**The one thing that asks less:** an address you saw in full on the card and said yes to opens later without a question.
Today "go to billing" would ask each time, because you did not say github.com. Addresses with anything after a `?` still
ask.

## Keeping the saved steps safe

Wrangle Voice may click and see the screen; other programs may not. If any program could edit the saved steps, it could
borrow that power. So:

- The app itself keeps them, signed with a key in the Keychain that only the app may read (it has a fixed Apple
  signature, so this should work; it is the first thing to prove).
- It hands them to the tool through the pipe the agent's rules already use, never by a file or a variable.
- A changed file is refused with a clear message.
- Button names come from web pages. They are shown and compared, never treated as instructions.

The command-line side already has saved skills with replay (`UiSkill`, `SkillStore`, `replay_skill_steps`). The step
format and the "exactly one match" rule are reused. Its files in `~/.config/wrangle/skills` are not: they are unsigned.

## Stages

| Stage | What you get | My time |
|---|---|---|
| 1. Remember, run, show, forget | "Go to billing" in about 1 to 3 s instead of 36 | about 1 hour |
| 2. Repair | If a step no longer fits, the agent carries on from there, told what is done. Then: "Save the new way?" | about 40 minutes |
| 3. Your names for buttons | After the agent finds "my avatar" on GitHub, Wrangle offers to remember it for that site | about 40 minutes |
| 4. One blank | "Letter to ...": the opening steps run at once, the agent only writes | decide after a week |

The seconds in stage 1 are an estimate, not a measurement. My times go by tonight's pieces, which took roughly 25 to 50
minutes each with tests and a round in the silent test Mac. Each stage includes a security check before it is installed.

## How we know it is good

- In the silent test Mac: 5 saved tasks, 10 replays each. Goal: at least 48 of 50 finish, and none does anything wrong.
- Traps: two buttons with the same name, a renamed button, another site under the same tab, a dialog in the way, a
  Delete button where the saved one used to be, an edited file, speaking in the middle. All must stop or ask.
- With you: save "go to billing" and use it for a week. If you save fewer than three things in that week, stages 2 to 4
  are not worth building.

## Your choices

1. **How something gets saved.** Only when you say so (my pick), or Wrangle also offers after it has done the same thing
   twice.
2. **Saved addresses open without asking** once you have approved them on the card (my pick), or ask every time.
3. **First stage alone** (my pick), or 1 to 3 in one go.
