# Changelog

## [Unreleased]

## [0.12.1] - 2026-12-31

### Changed
- In pi, Wrangle's tools take almost no room in a new chat: `tool_search` loads each when it is needed. Their safety rules
  stand in each tool's description, and how-to rules come with its first answer.

### Fixed
- In Safari, choosing an option of a menu works in one `steps` call after another change to the page, and the list shows
  what is chosen now. It stopped with “matches multiple actions”, or showed only the option itself.

## [0.12.0] - 2026-12-31

### Added
- The voice agent can work in terminals, and in vim, Neovim and nano there. Ordinary commands run at once; deleting,
  overwriting, `sudo`, installs, `git push`, code piped into a shell and programs it doesn't know ask first, with the
  whole line in the question. It is not a sandbox: a build or script does whatever is written in it. Terminals were
  blocked before; code editor apps still are.
- “Delete this note” in Notes, and “delete this file” or “move this file to the trash” in Finder, need no question for the
  one selected item, as it can be restored. Shared and locked notes and deleting for good still ask.
- Full auto: “full auto on”, or the menu bar, answers every question yes until “full auto off”, an hour without a
  request, or the app quits. That includes buying, sending and risky terminal commands. Blocked apps stay blocked.
- An AI menu, and “use NAME”, pick the agent's model. `~/.wrangle/voice.json` names the models, and its rules keep
  chosen apps, sites or words on one model.
- `click "Edit" for "Blue Lamp"` clicks the control that belongs to that card or row. If that isn't clear, nothing is
  clicked and the places are listed with the text near them.
- By voice and without a model: “open Atlas and go to Blue River”, “refresh”, “the other window”, “scroll some more”,
  “move the mouse to the menu bar”, and numbers in words up to 999.
- “Play”, “pause” and “skip 30 seconds” work on YouTube, and “play” and “pause” on Music and Spotify.
- “Open display settings” opens that page of System Settings, “search the web for …” searches Google, and
  `voice.json` can hold your own links and app spellings.
- “Type green in the address bar” replaces Safari's address and leaves the browser's suggestions up.
- Named apps can be placed by voice (“Notes left, Safari right”), and “undo that” puts the windows back.
- “Remember that as go to billing” saves the steps of a finished task, to run again without a model.
- “Click my avatar” and “click my profile picture” can go straight to the agent after a page search finds no such name.
- Plain voice clicks and the agent ask before more risky actions, including Move to bin, Force push, Clear history,
  Start free trial and Make public. Plain Archive, Clear, Quit and Disable still need no question.
- On a web page a plain click can pick one link beside a heading that has the same words, even for part of a link name.
- A plain click can scroll a web page once to bring a uniquely named control into view, then checks the screen again.
- The agent can click icons and pictures. With each picture it gets the names that buttons without words have for screen
  readers (`aria-label`, `aria-labelledby`, `alt` and the like on web pages), such as “Open user navigation menu” for your
  profile picture on GitHub.
- "Go to billing" or "open billing", said to Wrangle Voice on a Mac when no app is named Billing, clicks what says so on
  the screen, with the questions any click asks. If nothing there does, the agent looks. It was refused before: "there is
  no app named …".
- "Open github.com in Safari" (or Chrome, Firefox, Edge, Arc…) opens the address in that browser, and "in a new tab" or
  "in my browser" in the default one. Every check of an address stays the same.
- Asked for a page of a site, such as "open GitHub billing", the agent may offer its whole address. You see it, and say
  yes, before it opens.
- Safari's own questions, such as whether to allow downloads on a site, are seen: `observe` and `act` show the text and the
  buttons, and page actions wait until it is answered. Cancel works at once; Allow and anything else needs the user's yes to
  that very question (`act REF --approve`, or `approve: true` in the Pi extension) and is pressed once.
- While a session listens, both of Wrangle Voice's recognizers expect the names of the controls in the front window, read
  in the background when the app or window changes and when you start to speak (about 150 ms and 150 names at most). A
  name of ordinary words, such as Rose, counts only after “click”. With 36 synthetic names in 4 voices, Parakeet heard
  83 of 144 clicks right instead of 68, and Apple's recognizer 114 instead of 83; ordinary commands did not get worse.
  Names stay in memory, and nothing is read in password managers, fields, documents or messages; see the README.
- A plain spoken click whose words are nowhere on the screen is compared by sound with the names of the controls there:
  `Heard “rows”, clicked “Rose”`. Only one clear match without a word that is risky or approves something is clicked, with every usual check;
  otherwise the names that come near go to the agent with the request.
  A name that only goes on where the other ends is not (“Dana” for “Dan”). Known limit: names that sound the same or
  nearly so, such as Rose and Ross or Maria and Mario, are not always told apart.
- A spoken request to open, switch to or hide an app that no app has the name of goes by sound too: `Heard “Botswana”,
  opened “Botsun”`. Only one clear match counts; otherwise nothing opens and the apps that come near are named. Names
  typed for `wrangle do` and the agent's still have to be right.
- Wrangle Voice expects the names of your apps after “open”, “switch to” and “hide”. Apple's recognizer, which was given
  no app names, now gets 20: those with unusual words, running apps first.
- A spoken “click” that was heard as another word still clicks: `Heard “Collect Study Bible”, clicked “Study Bible”`. The
  first word has to sound like “click”, and the rest has to be exactly the whole name of the only control that has it,
  with nothing risky about it. Otherwise the request goes to the agent as it was heard.
- `wrangle voice --mouse` and `WRANGLE_DIRECT_PRESS=0` make all clicks go by the mouse, as in 0.11.1.
- `WRANGLE_VOICE_TRACE=1` says whether a click was a press or the mouse, why, and how many milliseconds each stage took,
  and its times now have fractions of a second. Once the mouse takes over, the steps left share one line, and steps that
  start with a key or typed text have none. `WRANGLE_CLICK_TRACE=1` does the same for `wrangle do`. Never a name.

### Changed
- You can speak while the agent works. It holds, simple commands such as “scroll down” run at once, and corrections
  change its next step. After you switch apps it waits for “continue”.
- An exactly named app, address or settings page can open in a pause, before the sentence is over. With
  `--agent-direct`, the words so far can also go to the agent then. `--no-early-open` and `--no-think-ahead` turn these off.
- List rows that move or change their status are followed by name and pressed directly, for the agent too. On a busy
  Mac, Wrangle waits longer for the app's answers instead of giving up.
- A spoken yes counts while a paused player keeps the sound output open, if the Mac measurably played nothing.
- The agent reports simple orders itself when every step was seen to work, without another turn of the model.
- A harmless named mouse click can use one fresh picture without waiting for hover. This can miss a last-instant
  change of target. `wrangle voice --careful-clicks` restores the additional checks for voice and its agent.
- The voice agent can compose and type a draft without asking, including after “Continue”. Sending, replacing
  selected text and typing an unspoken secret still need approval.
- Voice treats “hmm”, “okay, thanks”, “bye” and the like as silence unless you’re answering a question. They no
  longer start or steer the agent on Mac or show an error on Linux.
- When an exact web link would beat a longer phrase, Wrangle checks for stray words drawn just outside the link too.
- A web click can skip the wait for words that the page puts out of view, and end the scroll wait once the control
  and picture stand still.
- A web click can take the quick way to an exact label in a table row with other plain text cells.
- Plain web clicks start the blue pointer while checking the drawing. A lone text label can take the same shortcut as a
  link. An unreadable icon with a unique name no longer has to wait for its name to appear as text on the screen.
- A plain click on a web page (“click billing” by voice, or `wrangle do`; not the agent's) looks for the control by its
  accessibility name first, and reads only the screen's text on it instead of the whole screen twice. The mouse still
  clicks, after all the usual checks. On a loaded page the control must show the words too. One whole name confirmed
  by the whole text drawn on that control can beat longer phrases (“comments” over “47 comments”). Two such links
  or two such buttons still need a number. Whatever is in doubt goes the way it did before. `--mouse` and `WRANGLE_DIRECT_PRESS=0` turn
  it off. Known limit: the same words in a picture, or typed into a field, are not noticed.
- A click on a wordless icon can still take the faster path when the text reader gives the drawing a box larger than
  the control, as long as its centre is on the icon.
- `WRANGLE_CLICK_TRACE=1` gives the stages of a click by the mouse too, as on every web page. A picture's text is used
  again only when every pixel is the same.
- The voice agent's plain click on a name that you said yourself is a press too, after all its usual checks. It reads only
  the screen's text level with the control instead of the whole screen twice: about half the time in a virtual Mac. What
  is in doubt or asks goes by the mouse as before.
- Wrangle Voice transcribes what you said and works out its steps while it waits to hear whether you are done, and throws that
  away if you go on. The length of that quiet is the same, and nothing is done before it is over. Not with `--speech apple`.
- A button that shows just the words you said but has a longer accessibility name (“Update”, called “Build 412 is in TestFlight
  · Update”) is pressed directly when the click is the whole request and the screen says those words exactly once, on a line
  of their own inside it.
- A spoken click that goes by sound (“rows” for Rose) presses the control directly instead of looking for the words for two
  seconds first. The screen's text is read once before, and words written there still win. Words that only appear a moment
  later no longer do.
- A plain click by name on this Mac (“click Rose” by voice, or `wrangle do`; not the agent's) presses the control through
  accessibility when it can, without moving your mouse or reading the screen's text. It has to be the only visible thing in
  the app with that whole name, a button, link, checkbox or tab of the app itself, and not covered, turned off or behind a
  sheet or dialog. It is checked again right before the press. A row of a table or sidebar is selected, and read back,
  if it is the last step. Web pages, browsers, Electron apps, clicks after a key or typed text and everything in doubt go
  by the mouse as before, usually up to about half a second later.
- In a request with several clicks, the next one waits until the press shows an effect outside its control and the window
  is still, or for a second, and always for a second when it has the same name. If its name is not there then, it looks
  for about one more second before the mouse takes over.
- A press is never repeated, even when macOS says it may have failed. If nothing shows that it worked, the result says so
  and the rest of the request is not done. The same request said again by voice then uses the mouse.
- A control of that name that is turned off is not clicked.
- When you stop listening, Wrangle Voice says “Take care now” instead of “Session ended”.
- Known limit: a see-through cover that accessibility does not report is not noticed, and the control under it is pressed.
- Known limit: when a window pauses for longer than a quarter of a second while it loads, the next click may press an old
  control of that name.
- A request that is stopped lets go of the mouse and keys, then gives a picture being taken up to 0.3 s to finish, so that
  macOS is less likely to ask about screen recording again.
- Apple's recognizer uses its dictation model when there are names to expect, if that is installed, as the other one
  takes no names.

### Fixed
- Buttons repeated on every card, such as Edit, are no longer chosen by the agent counting them in the picture, which
  could open the wrong one.
- A web control known to be covered at its words can no longer be clicked by rereading them through the cover.
  Modal page dialogs restrict named clicks to dialogs, but a cookie banner need not block the page.
- The Mac agent reads an open menu separately from the document behind it, so it can find short items like
  Delete in Notes even when the app reports no focused window. The item still needs a matching screen and menu name.
- The Mac tool builds with older Swift compilers again.
- A yes that arrives just as a question's time runs out no longer counts.
- When Safari's helper stops, the error always says why. The reason could be missing on a busy computer.
- Changing the system clock no longer changes how long Wrangle waits for the screen to settle or a click to take effect.
- A mouse click by accessibility name also checks what is drawn on the control, before and after the mouse arrives.
  A risky word you did not say (such as “Delete” on a button called “Billing”) stops the click. The agent asks instead.
- An address opens when the default browser is an app that hands addresses on to one, such as URL Router, Choosy or Velja.
  Wrangle waited for that app to come to the front, which it never does.
- What the agent draws is still there when its answer tells you to look at it; it went away as soon as the agent had
  finished. A circle or box around something at the edge of the screen, such as a profile picture, is drawn too.
- Wording that Wrangle does not understand is reported to the agent as that, not as "Blocked", so it tries other words.
- Cancelling a subscription, membership, trial, booking or account asks first, as deleting and buying do.
- In Safari, a checkbox or radio button the page draws over a transparent native one is listed and can be pressed.

## [0.11.1] - 2026-12-24

Not published on its own; these changes first came out with 0.12.0.

### Security
- Wrangle Voice no longer lends its Accessibility and Screen Recording permissions to any program that starts it. In
  0.11.0 it ran the interpreter, script and pi its command line named. What it may run is now fixed in the app when
  `wrangle voice` builds and signs it, with a digest of each file (Ruby and its library, the gem, the compiled tools);
  it checks them, runs its commands with a short list of environment variables, and refuses with a message once
  anything has changed. pi and the agents' relay run without the app's permissions. The app has the hardened runtime.
  This does not stop a program running as you that makes an effort: it can still click and type without your yes. The
  README lists the ways that stay open, above all signing with your certificate, and swapping a file after the check.
- **Do this once:** the app has a new bundle identifier, so that an old copy cannot use the permissions of the new one.
  Allow Microphone, Accessibility and Screen & System Audio Recording for it, and take them from the old one with
  `tccutil reset All com.ericboehs.wrangle.voice` (and `com.ericboehs.wrangle.voice.test`).
- After an update of the gem or Ruby, or an edit in a checkout, quit the app and run `wrangle voice` again. Without a
  signing certificate macOS then asks for the permissions again.
- `wrangle voice --heard TEXT` needs `--dry-run` or `--test-build`.
- `wrangle voice --key` needs Control or Command and one more modifier: with `--key e`, ordinary typing would have
  started a session. The default, Control–Option–Space, is unchanged.
- The speech model is loaded only if each of its files is the one this version was made for, checked after the download
  and at every start; otherwise Apple's is used, with a message. A model already downloaded is kept if it is the same.
  Variables such as `REGISTRY_URL` no longer change where it comes from.
- The voice agent's approvals, what you said and the apps it may act in no longer pass through files that a changed pi
  could write, but over pipes between `wrangle agent` and the tool that clicks. A no or a correction takes back a yes
  that was not used yet, and once you speak during a step, the steps after it in that call are not done.
- The overlay that draws the pointer runs without the app's permissions when the app starts it.
- `wrangle voice` lists what changed since the last build before it signs the app again, or says that it has none to
  compare with, and reminds you once to take back the old app's permissions.

### Changed
- `wrangle voice`, its agent and `wrangle do` on this Mac put your mouse back where you left it when the request ends, is
  stopped or fails, unless you moved it meanwhile. Before, it stayed at the last click.
- While the blue pointer shows, the macOS cursor is hidden, so there is only one. It is back when you move the mouse and
  at the end, also after a crash, and the blue pointer then goes at once instead of after five seconds. An overlay
  still running from before the update keeps the five seconds until it quits.
- A plain “scroll down” or “scroll up” on the Mac goes two thirds of the window's height; it was three quarters.
- `wrangle voice` opens only the input device and no longer uses macOS voice processing, which tied it to the sound
  output and took 8.5 s with some USB devices. Microphone permission is settled when the app starts. The microphone
  now hears the Mac's speakers, so speech from a video can be taken for a request.
- A spoken "yes" counts only if no app had its sound output on from when the question appeared until the yes ended.
  Otherwise the panel names the app and puts the question again. An app that keeps an output open in silence blocks it
  too.
- The voice agent can use the Claude and ChatGPT apps, which it refused before. It asks before Return or space, before
  a Send, Run, Approve or similar button (also when the click named only another part of its text, as far as the
  button can be read), and before a click on anything you did not name.
- Plain spoken commands in either app ask before Return, space, a single letter or digit, and a click on Run, Approve,
  Yes, Continue, Always or similar. They go by the words you say, not by the button found.
- A click told by description (“click the one with the M6 chip in the title”, “the second …”, “the top result”) is no
  longer looked for as a label: `wrangle voice` hands it to the agent if there is one, and `wrangle do` refuses it.
  Quoted words, and names with capitals such as “The Last Kingdom”, stay labels.
- With `--agent-direct`, a request whose first click finds its words nowhere, or in several places, goes to the agent
  instead of ending in “Not done”, as nothing was sent. `wrangle do` on this Mac exits 7 in that case, not 1.

### Added
- The voice agent can right-click and pick from the menu (“right click on Rose and close the session”). It asks before
  an item you did not name and before a risky one such as Delete, Move to Trash or Share. A yes is only for the menu that was open then.
- `wrangle voice` and `wrangle do --here` place the front window on the Mac by plain words, with the positions Raycast
  has: halves, quarters, thirds, fourths and sixths ("put this on the top half of my screen", "first two thirds"),
  maximize and almost maximize, center, bigger and smaller, "move the window left", next or previous display, full
  screen, minimize and restore. "Next space" switches spaces. The voice agent can do the same. Each window has
  an earlier place of its own to restore, and a size or place an app did not take is said.
- `wrangle do` and `wrangle voice` go to a browser tab by number: "go to the second tab", "click the 2nd tab", "tab two",
  "switch to the last tab", and with an app, "go to the 2nd tab in Safari", which brings it forward first.
  "Next tab in Chrome" and "close this tab" work too. "Last tab" alone still means the previous one. In an app not known to have tabs a number
  is refused.
- Scrolling by an amount, without a model: “scroll up just a little bit”, “slightly”, “a bit more”, “scroll way down”,
  “a lot”, “half a page”, “two pages”, and “scroll to the top”, in `wrangle voice` and `wrangle do` on the Mac and
  Linux. The voice agent can ask for the same amounts.
- `wrangle voice`, its agent and `wrangle do` on this Mac show what they do, as the Safari and desktop drivers do: the
  blue pointer glides to a click before it lands (350 ms; `WRANGLE_POINTER_MS`), and a caption shows keys (`⌘T`) and
  typed text. In a password field, one named like a secret (PIN, API key, card number…), or one that cannot be read, it
  shows only a character count.
  `WRANGLE_SHOW_POINTER=0` turns it all off.
- Control–Option–Y says yes to a question in `wrangle voice`, for when a spoken yes cannot count. It is taken only
  while a question is up, and counts from 1.2 s after it appeared.
- `click the second "Add to cart"` (first, 4th, last…) picks one of several places that say the same, counted from the
  top, on this Mac and over VNC (`"number"` in a `steps` batch). The voice agent, which clicks only by text, can now
  choose among identical titles and buttons, and the error it gets lists the places by number and says how to choose.
  A yes to such a click is for that button in that row.
- The voice agent asks before a click on Archive, Clear, Quit, Disable, Sign Out or Log Out too.
- `WRANGLE_VOICE_TRACE=1` also says why a step of the agent's failed.
- A click by name also finds a dialog another process has on top of the screen, such as the App Store's “Close This
  App to Update”, and the voice agent's pictures show it. In `wrangle voice` every button there but Cancel, Not Now,
  Later and the like asks for your yes; `wrangle do` in a terminal stops instead. Password and Touch ID prompts are
  never pressed, and the agent never answers permission or downloaded-app prompts.

### Fixed
- When the permission to control the Mac is missing, Wrangle Voice and `wrangle do` also give the name macOS 27.3 has
  for it, System & App Protection Override: Privacy & Security has no Accessibility there.
- Wrangle Voice writes why it did not start to stderr at once, not only after its message is closed.
- Wrangle Voice starts again as it last did when macOS reopens it (“Quit & Reopen” after a permission change) or you open
  it from Finder. It said “Wrangle Voice did not start”. It remembers the shortcut, the speech and agent options, and
  nothing else; if it already runs, the second copy quits.
- `wrangle voice --build-only` no longer starts the pointer overlay.
- `wrangle do "open ADDRESS" --here` on Linux no longer reports a failure when the page opened but no window title
  changed, as when it was open already. It goes by how `xdg-open` ended and says that nothing changed; when `xdg-open`
  fails, that is reported at once with its exit code. On Omarchy, whose default browser is an entry that starts another
  one, the window of that browser is recognised.
- On Hyprland, `wrangle do "press super+2" --front` and `wrangle here key super+2` work from an empty workspace. Other
  keys and typing are still refused when no window is in front. `wrangle voice` takes such Super shortcuts there too,
  after asking as it always does for them.
- `wrangle do` and `wrangle voice` take unquoted text after "type" whole: "type hello, world and more" was refused or cut
  up at the comma and the "and". A "then" ends it, and so does an "and" or a comma right before a command ("type hi and
  press enter"). A single word such as "paste" after "and" is now text; say "then paste". A send, submit,
  post, delete, undo, save, reply or publish at the very end ("type I'm running late and send it") is not typed: the
  request is refused, or goes to the agent. Several quoted pieces (`type "a", "b"`) keep all their quotes, and a spoken
  sentence that begins with "And" or "Go" keeps its full stop, also after a quote.
- `wrangle do "second tab" --front --dry-run` on the Mac looks up the app in front as the real run does. It showed a
  key for apps where the run refuses.
- "Go to the pricing page", "open my chat" and the like are no longer taken for app names, which ended in "there is no
  app named"; `wrangle voice` hands them to the agent.
- Clicking by name finds a title of four or more words that wraps over lines, and words with punctuation on the screen
  that was not given (“M6 chip” for “M6 chip,”).
- A click by name on this Mac (`wrangle voice`, its agent, `wrangle do --here`) also goes by what the front window's
  controls are called to accessibility, when the screen's text does not show the words or shows them in several
  places. "click Wrangler" can find an icon with a label too small to read. Two controls of one name stop it. An
  agent's click is judged by everything the control says of itself; a plain one stops at a risky word in the name that
  you did not say. A window that cannot be read whole in 1.5 s is not clicked this way.
- Spoken commands that start politely or with a hesitation ("Alright, can you open Notes, please?", "click uh Send",
  "alright, stop listening") run directly instead of going to the agent.
- “open uh.edu” keeps its “uh”: hesitations are not taken out of names and addresses.
- `wrangle voice` opens microphones that hand over more than 4096 frames at a time.
- `wrangle voice` builds its screen tool before the app starts, not during the first request after an update, which
  could sit for over twenty seconds.
- A click by name on this Mac lands on another row far less often when the list moves meanwhile: the words must still be
  at that place in a second picture, with the pointer on or off, and right before the button goes down a small new
  picture level with it is compared, and what accessibility says is there. If that is another row, nothing is clicked. A
  row that shows its time or a card that lifts under the mouse does not stop the click.
- Where several places say the words, everything level with this one counts but common punctuation: numbers, times and
  symbols too, such as Invoice 101 and Invoice 102, 9:00 and 10:00, or C++ and C#. Where only one does, it is not
  clicked when the text nearest to it has clearly become another's.
- Still open: a list that moves in the last few hundredths of a second before the press, or in up to about half a second
  when something level with the button keeps moving, such as a progress bar; rows that differ only in a picture, in
  punctuation such as the minus of -5 or a bullet, in a time that one of them lacks, or in text that is not level with
  the button, where accessibility does not tell them apart either; and beside the only button of its kind, a change of
  only numbers or symbols, or to text that holds the old one, as from Ann to Joanna. A button that several rows have is
  not clicked while a number or time level with it runs on, or when the mouse brings up more text than a time.
- Shortcuts on this Mac, such as a tab by number, were now and then lost while reported as done; the keys are sent with
  short pauses.

## [0.11.0] - 2026-12-23

Wrangle Voice works in sessions on the Mac: start one and just talk. It has a first Linux version on Omarchy, clicking
by name gets past Omarchy's dock and notifications, and long Mac lists such as Mail's messages can be read and picked.

### Changed
- `wrangle do` on Linux checks a voice preview against the run, as on the Mac: a request whose steps changed
  between the two sends nothing.

### Added
- `wrangle voice` on Linux (Hyprland, tried on Omarchy): tap a key to talk, tap again to send, Esc cancels, for the
  plain requests `wrangle do` understands there, clicking by name included. Speech is a voxtype daemon of wrangle's
  own (Parakeet Ultra Q8_0; its own config and runtime directory, nothing of the user's voxtype or Omarchy's
  touched). The panel is wrangle's own layer-shell surface (GTK 4, gtk4-layer-shell), in the Omarchy theme's
  colours, never a notification, never with the keyboard, and off the screen while a request reads it. Risky clicks
  and keys ask first, as on the Mac, plus Ctrl–Q, Alt–F4, Delete and any Super chord; requests it does not understand say the agent
  is not on Linux yet. `--bind` binds the key until it quits; otherwise it prints the line for `bindings.lua`.
  `wrangle doctor` says whether voxtype, the model and the panel are there. One runs at a time; the run is pinned
  to the confirmed window (`wrangle do --front --window ADDRESS`); a stop is never lost, and a cancelled
  transcription never becomes the next request's words.
- `wrangle voice` works in sessions: Control–Option–Space starts one and ends it, the microphone stays open, and
  each sentence is acted on when you stop talking (FluidAudio's voice detector, ~0.8 s of quiet), with replies
  under a Listening panel. Nothing needs sending any more. Say "stop" (or Esc) to stop only the current action,
  "stop listening" to end; two quiet minutes end it too, and another app using the microphone pauses it. Every
  question (risky steps, "Ask the agent?", questions to your agent sessions) is answered by a short spoken "yes"
  begun at least 1.2 s after it appeared, with voice processing taking the Mac's own sound out of the microphone;
  without voice processing spoken yes is off. One pi runs for the whole session (`wrangle agent --session`), so
  follow-ups like "no, the other one" work and the agent can ask; each sentence keeps its own guard, pinned app,
  typed-words limit and time limits. Speaking while the agent acts holds it and corrects it; your own mouse or
  keyboard pauses it until you say something. A sentence said during a local command runs next. "Stop", "stop now",
  "no, stop" and the like, or Esc, end the step in progress, typing included, and "Stopped" shows once it has exited.
  A yes that comes too soon leaves the question up. During a call nothing is transcribed or kept. The microphone is
  opened again when headphones come or go or its sound stops, but a slow one that still runs is kept. While something
  runs, any short sentence with "stop" in it stops it ("stop typing", "I said stop"), except about media ("stop the
  music"); "wait" and "hold on" keep the agent held until the next sentence. If pi is missing, the panel says so.
- `wrangle voice` no longer freezes while macOS opens the microphone: the panel says "Opening microphone…" until sound
  arrives, and the shortcut cancels. When voice processing takes more than two seconds, the session listens without it
  (spoken yes off, and the panel says so) and changes over once it is ready, between sentences.
- `wrangle voice` now is its icon at the top of the screen with one bubble beside it. A red dot on the icon means it
  listens, an orange one that it asks. The bubble shows what you say, what runs, and then the answer, with room for a
  long one: it stays while you go on talking, until the next result, a question, a click by Wrangle or the end of the
  session; "stop", or Esc while it is being read, puts it away. Only Wrangle's own questions are bold and have Yes and No
  below them, to click or press the key of; clicks that a program sends do not count. They are one sentence now: "Click “Delete” in Notes?"
- A noise while the agent works no longer ends its step: it waits, and goes on when nothing was said.
- Programs that only pass sound on, such as SoundSource, no longer keep a spoken yes from counting.
- A box the agent draws to show you something is one neat line. A drawing goes when you click or scroll.
- Selecting text on this Mac: "select the word budget", "select the second paragraph", `select "Main Street"`,
  `select from "Dear" to "Yours"`, by accessibility in a text field, else with the mouse where the screen reads so. When
  several places read the same nothing is selected. "Copy", "cut" and "paste" alone now count as voice requests, and
  "copy that", "paste it here" and the like are understood.
- The voice agent can select, copy, cut and paste when the user's own words plainly ask for it, and otherwise asks first. It pastes only into text fields, never a password or address field, and asks before pasting
  a clipboard marked secret. A plain spoken "paste" asks then too, and in a terminal.
- While text it selected may still be selected, the voice agent asks before any key that could replace or delete it
  (Return, Tab, Space, Control–D…), not only Delete and typing. A selection on this Mac that cannot be checked stops
  the request before a cut, a paste, typing or anything else but a copy.
- A copy or cut on this Mac that puts nothing on the clipboard now fails instead of passing silently.
- Plain voice commands also ask about Reply, Publish, Order and the agent's other risky labels, about Return in chat
  and mail apps, about Shift–Command–D in Mail, and about Command–Return outside TextEdit and Notes.
- `wrangle voice --test-build` builds a separate app that takes audio files (`--audio`) in place of the microphone; the
  real app refuses them.
- `wrangle voice` (macOS 26+) adds a menu-bar shortcut (tap to talk, tap to send) to speak `wrangle do` requests on this Mac, with
  on-device recognition, a dry run and a short tap to confirm risky clicks and shortcuts.
- `wrangle voice --agent` offers a confirmed pi fallback for requests it does not understand, and `wrangle agent`
  runs it directly on macOS. It is opt-in and guarded: it stays in the apps confirmed or opened, types only whole
  words that were said, opens only sites that were named, and refuses sending, buying, deleting, pasting, terminals
  and password stores. The README says what the guard does not cover.
- Voice and the agent ask less often. Plain voice commands no longer ask about Clear, Archive or Command–Q. The
  agent no longer asks about clear, replace, archive, comment, share, follow, like, leave, run, execute, commit,
  push, log out, sign out, paste or auto-fill labels. OK, Yes, Continue, Confirm, Accept, Agree and Approve ask only
  when the dialog around the button says a risky word, or cannot be read (as are Proceed, Sure, I understand and
  Got it). A paste or auto-fill menu item still asks, and so does a Paste button or item when you did not
  plainly say to paste.
- `wrangle voice --agent-direct` sends a request it does not understand straight to the agent, without the offer.
- The voice agent asks instead of refusing, and takes corrections. Before a risky step (a Send or Delete label,
  Return in a chat, text or a site you did not say, Command–Q or –Return) the panel shows the app and exactly
  what will happen; a tap allows that one step once, Esc says no, holding speaks a correction instead. A tap begun
  within 1.2 s of the question never approves, and no answer in 30 s is a no. Tap the talk key while it works to
  speak a correction, which it follows before its next step; saying "stop" stops it. Password stores and fields,
  terminals, editors, launchers, settings, other apps and non-`http(s)` addresses are still never touched.
  `wrangle agent` asks at a terminal (y/N), runs pi in RPC mode, and with `--protocol` talks line-JSON to the app.
  The agent now has five minutes, not counting time waiting for you (a correction pauses it for two minutes at
  most). An approved step still gets every screen check and waives only the exact question asked
  (`this-mac --allow-ask`); questions quote only the risky word and show hidden characters as codes.
- The voice agent shows instead of doing when asked where something is or how to do something: a `draw` tool
  puts a hand-drawn circle, box, arrow or short label (a few numbered for steps) on text it finds on the screen or
  on a point of its last picture, Retina mapped. The app draws them in a click-through overlay below its panel,
  never in the panel's area or the agent's pictures, gone on the next request, before each act step, on any question and after 15 s
  (Esc is not taken once the agent is done); at most five outlines, no fills, labels only a step number or 24
  plain characters with no risky word, beside their target and never over other text on the screen. A point is
  the centre of its mark, in a picture of at most 1280 pixels, and refused once the app is on another display. No input is
  sent, so nothing is asked. `wrangle agent --protocol` sends them as `draw` lines; `this-mac --locate JSON` finds
  text in screen points.
- `this-mac --front|--app NAME --shot OUT.jpg` only looks.
- `wrangle voice` acts on what Parakeet Ultra (FluidAudio 0.18.8) hears in the whole recording, with Apple's live
  transcript in the panel while you speak. The first start downloads the model (~630 MB, once); until then, or if it
  fails, Apple's words are used and the panel says so. It listens harder for installed app names that are not
  ordinary words. `--speech parakeet|apple` chooses, `--no-vocabulary` drops the names, `--transcribe FILE` uses the
  chosen one, and `--keep DIR` saves each recording and what both heard. Parakeet's punctuation ("Command-Shift-T.",
  "Double-click", "github dot com", two sentences) is rewritten so `wrangle do` reads it.
- Ask your named pi sessions by voice through pi-agent-link's relay: “ask Builder what broke the build”, “tell
  Wrangler to run the tests”, “ask my agents who is busy”. Names are matched forgivingly but never guessed; a tap
  confirms the exact words and the full session name; the answer shows in the panel and its first sentences are
  spoken (`--no-speak`), cleaned of control, bidi and zero-width characters and never acted on. `wrangle agents
  list|parse|ask` does the same from a terminal; without the relay, agents are simply not set up.
- Natural status questions that name one live session (“what's Builder doing”, “Wrangler status”, “check on
  Builder”, “go to Builder and ask it for a status update”) and fillers before ask/tell (“hey, ask …”) reach that
  agent as “What's your status?”, with the usual confirmation; anything naming no live session routes as before.
- `wrangle do "hide Slack" --here` hides a running app without opening it; `hide` alone is Command–H.
- Clicking by name on a Hyprland desktop: `wrangle here click-text NAME` and `wrangle do "click NAME"` (also double
  and right click) with `--front` or `--app`. The text of the front window is read with RapidOCR, an optional python
  reader set up as `wrangle doctor` says (`WRANGLE_OCR`, a path or a name on `PATH`, or `~/.wrangle/ocr/venv`). A
  name that is there twice is refused. The window is read once at its own size (up to 1920 pixels), after a pointer
  over it moves to its corner so a lit button does not hide its text. Nothing is clicked when the window was still
  moving while its picture was taken, when another window or a notification lies over the name, when another window
  is in front under the pointer, or when the window or the pixels around the name changed after the picture (a
  blinking cursor is waited out once). A reader that cannot start stops the request before anything is sent, and
  says what it printed last; `wrangle doctor` says first that starting it may take minutes. Places are pixels of
  the screenshot, and the pointer stays where it clicked so a dialog the click opened keeps the keys.

### Fixed
- On this Mac, “open text edit” opens TextEdit: an app's name matches when it differs only in spaces, hyphens or letter
  case, for open, switch to and hide. The exact name wins, and a name that fits two apps is refused. The agent must
  still use the app's own name, and its blocked apps are blocked however they are spaced.
- macOS apps: a list of more than 40 rows, such as Mail's messages, is listed by the rows on screen (sender, date,
  subject), and those can be selected; before, reading rows that were scrolled away used up the time. The other
  controls of the window work too. "Look closer" on the list reads further, but in Mail it can run out of time, and
  then nothing in that closer view can be acted on.
- In a window with rows off screen, one of them may read the same as a listed row. So `steps`, saved skills and
  planned steps do not pick a row by its label (use its ref, in `act` or as the first step), and `--approve-op` and
  `--allow` approve nothing there: approve the ref. The approval shows the text of the row the control is in.
- While a selected row is off screen, or a list cannot say what is selected, only selecting something is offered in
  that window: "Archive" or Return would act on a row nobody saw.
- macOS apps: a control that would not say what it can do counts as a possible twin of one with the same role and name,
  so neither is acted on. Before, it was left out and the other one looked unique.
- A row of such a list is acted on only while it is the same element with the same text, in a list of the same
  length, and unlike the rows next to it, which must be readable; otherwise the action is refused and nothing is
  sent. This needs the kept helper: with `WRANGLE_MACOS_HELPER` or `WRANGLE_MACOS_HELPER_ONESHOT=1` a window with such a list is read-only.
- A macOS snapshot stops reading after 15 s, and one read may take 3 s. What was not read by then, or did not answer
  (a timeout, a control that went away), makes the view incomplete, and actions are refused. An app that twice
  answers a plain failure for a detail such as a description or an action list is taken to have none.
- Clicking by name on Omarchy works in the bottom third of the screen, where its hidden dock's layer lies, and while
  a notification shows elsewhere. For those two layers wrangle now checks what is really drawn around the name (the
  window's own picture against the screen, with `grim` 1.5) and still refuses under or near a toast or the dock, and
  along the edge of an auto-hidden dock. Beside a toast too, within the box around all of them, which takes clicks.
  A picture `grim` cut short proves nothing. Any other layer refuses the click as before.
- "Click Save." with the full stop speech ends a sentence with clicks Save. A name in quotes is kept as said.
- "Close the window", "close this window" and "close window" are understood: Command–W on the Mac, and on Hyprland the
  front window is closed by its address. Voice asks first when that is a terminal (or a window with no class), or when the
  request has any other step; on its own, in any other app, it runs at once.
- Voice on Linux runs a request only in the window that was in front at the tap that sent it. One that came to the
  front while the words were transcribed used to get it.
- `wrangle doctor` no longer says speech is ready when voxtype's `voxtype-gguf-worker` is missing, and
  `wrangle voice` finds the worker of a release download, which keeps a longer name. A system package's worker is
  taken before one on `PATH`.
- `wrangle act` says when only the page's title changed, instead of "changed nothing".
- `wrangle atspi observe` lists a GTK 4 menu button once.
- On Hyprland, a dialog that opens a moment after a key or click no longer stops the rest of a request.

## [0.10.0] - 2026-12-22

Wrangle now runs on a Linux desktop too, in part. On Omarchy (Hyprland) it reads and presses apps, drives Chromium,
takes screenshots, types, clicks and runs plain requests.

### Added
- Wrangle runs on a Linux desktop, in part: `wrangle atspi` reads and presses the apps right there without ssh, pages
  open in Chromium by default, and `wrangle doctor` says what is missing. What needs Swift says so.
- `wrangle here` on a Hyprland desktop lists windows, takes screenshots, presses keys, types, clicks and scrolls, and
  `wrangle do` there does shortcuts, typing, scrolling and opening apps. Nothing is sent while the screen is locked.
- `THIRD_PARTY_NOTICES.md`: the MIT notices of zDesk, OpenScreens and rootshell-vnc, whose work on Apple's
  messages the VNC client builds on.

### Changed
- With a session, `wrangle vnc` waits after input until the screen is quiet instead of a fixed time, and
  `wrangle atspi` asks a check box itself whether it changed instead of reading the whole app. On the quick suite
  the agent needed about an eighth fewer calls; the time per task stayed about the same. The VNC wait lasts at
  least 0.5 s once the screen changes, so a button lighting up is not taken for the page.

### Fixed
- On Hyprland, shortcuts press the key they name on any layout: the keyboard is always the US one its keycodes
  belong to, so `ctrl+a` is no longer `ctrl+q` on AZERTY.
- On Hyprland, keys and clicks go only to the window they were meant for, not to another window of the same app,
  such as the one under the pointer after a scroll; a dialog the app opens itself, as `ctrl+s` does, still gets
  them, and once it closes, the window it came from gets them again. `wrangle do` leaves the pointer where it
  scrolled. A file dialog of the desktop portal is another process, so it still stops a request.
- Opening an address waits for the default browser's window it used last, never another app whose title changed;
  without a known default browser, for the front window to change. Starting an app waits for that app's window
  rather than any new one, and takes any new one only after a while.
- `wrangle here` maps points on a rotated monitor, and takes negative numbers anywhere after `scroll` or `type`.
- `wrangle atspi` asks again for a control's press action when the app was busy, instead of forgetting it,
  and does not ask again of a control that said it has none.

## [0.9.1] - 2026-12-22

**Upgrade from any gem since 0.7.0:** in those, `wrangle vnc` could not start from the installed gem.

### Added
- `wrangle do` says when a click changed nothing on the screen, on this Mac and on a VM. "ok" alone only meant that
  the click was sent. When the screen was already moving by itself it cannot tell, and says nothing.

### Fixed
- `wrangle vnc` and `wrangle do` work from the installed gem. No earlier gem with `wrangle vnc` could build its
  client: the gem leaves out the Swift tests, but the package still asked for them. Only a source checkout worked.
- `wrangle do` on this Mac clicks where the text is when the menu bar is not in the picture (hidden, or on another
  display). It clicked too high by the distance from the top of the display to the window, and said "ok".
- `wrangle atspi set-text` in a number box or a dialog's text field is really applied. LibreOffice showed the new
  value but kept the old one until the focus left the field, so wrangle now moves the focus away and back. A number
  box that rewrites the value in its own unit (`20 mm` as `0.79"`) is confirmed when it is the same amount, and a
  colour when it comes back in capitals.
- `wrangle vnc steps` and `wrangle do` keep seeing a VM's screen while something on it moves. Without a session, an
  update was cut off halfway, and the rest of the batch worked from an old picture without saying so.
- A failed Swift build reports a short error instead of the path of every source file.

## [0.9.0] - 2026-12-22

Several actions per turn, lighter turns, and plain requests without a model. On six OSWorld office tasks the
median times add up to 205 s instead of 509 s with 0.8.1, and 17 of 18 runs passed instead of 9 of 12.

### Added
- `wrangle vnc steps --batch JSON`, and `steps` in the pi `vnc` tool: 1 to 16 clicks, keys, typing, scrolls and
  drags in one command, with one look at the end. The whole batch is checked before anything is sent, and it
  stops before a ref whose place on the screen has changed.
- `says` clicks what the screen says: `wrangle vnc click --says "Sort Ascending"`, or in a step, so one batch
  can open a menu and pick from it. Of several places it takes the one that just appeared; if that does not
  settle it, it stops and lists them.
- A step can say what it should lead to: with `"expect": "D1"` the batch stops after that step unless the
  screen then shows that text, so a click that landed on the wrong cell does not get a column typed into it.
- `wrangle atspi steps --batch JSON` and the pi `atspi` tool's `steps` action run up to 16 presses and
  text sets in one ssh call, can pick what an earlier step opens by name, and stop at the first step
  that is not confirmed.
- File uploads: `input[type=file]` controls (including hidden ones, shadow roots and same-origin frames)
  appear as `upload` actions with their label, `accept` and `multiple`. `wrangle act REF --file PATH`
  (repeatable for multiple), the pi `safari` tool's `file`, and `steps` give the input the file
  directly without the macOS file picker or bringing Safari forward, and report what the input took.
  It works with Safari and `--backend cdp`, also when Chromium runs on another machine; the MCP
  backend refuses. Uploads are capped at 128 MiB and refuse hidden paths, `~/Library`
  (except Mobile Documents), and key or credential file types. Only the file name and size are
  reported.
- `wrangle do "REQUEST"` sends a plain request to a VNC guest without asking a model: "next tab", "press
  ctrl+s", "click Save", "type hi", "open example.com", or several joined by "then" (about a second for a
  shortcut). A request with any part it does not know is refused before anything is sent.
- `wrangle do` also works on this Mac: `--here` when the request opens an app itself, `--app NAME` for a
  named app, `--front` for the one in front. It stops when another app comes to the front, and does nothing
  while the screen is locked or, for typing, while a password field has the keyboard.

### Changed
- `wrangle vnc ground` finds more: the small model now hits 53 of 59 test targets through its server instead of 43.
  It gets the picture before the words (48 of 59), and looks a second time at the part around its first point, for
  about 0.6 s more. `WRANGLE_VNC_GROUNDER_CLOSEUP=0` turns the second look off.
- Commands start in 0.04 s instead of 0.12 s: each loads only the code it needs.
- The pi tools send only their newest screenshot to the model, and `vnc` sends JPEG. pi resends the whole
  conversation with every request, so each old PNG made every later turn about 0.8 s slower. The session keeps
  them all; `WRANGLE_KEEP_SHOTS` sends more. `--shot` writes a JPEG when the path ends in `.jpg`.

### Fixed
- `wrangle vnc scroll` scrolls. It sent the wheel's button numbers where the protocol wants one bit per button,
  so scrolling down clicked left and right together, and scrolling up clicked right. A notch is about 100 pixels.
  Sideways depends on the server: a Mac guest cannot do it, which is refused, and wayvnc ignores it.
- The pi `vnc` tool shows the model its close-ups (`screenshot` with `ref` or `region`); only the file's path
  reached it before.
- `wrangle atspi` no longer suggests Chromium's flag when LibreOffice stops answering, as it does while a chart
  is being edited, and says that a dialog may take a `set-text` only after Return or Tab.

## [0.8.1] - 2026-12-21

Fixes for actions that reported the wrong thing.

### Fixed
- `wrangle atspi press` in LibreOffice Calc said "confirmed" for a press that did nothing while cells were
  selected: Calc gives selected cells a new identity on every read, and each counted as a change. Cells
  with the same content in the same place are now the same cells.
- Picking a drop-down item with `wrangle atspi press` works in LibreOffice, GTK3, Qt, Chromium and Electron,
  and is confirmed only when the drop-down itself reads back the choice. A closed Qt drop-down must be
  opened with a `wrangle vnc click` first. GTK4 items offer no press: click them over VNC at their point.
- Safari: radio buttons, checkboxes, switches and checkable menu items show their real state (`[selected]`,
  `[not checked]`, `[mixed]` and so on) instead of the form value "on", also when a long label is cut.

### Changed
- README: wrangle is described as full computer use, with what drives a Mac, a Linux desktop or a VM, what
  each needs and what it holds back; a demo film; and install steps that no longer pin 0.2.0.
- Bench: `--suite quick --record` films a run on the Omarchy guest, with an overlay of what the agent does.
- CI runs on Linux, with one macOS workflow for what only a Mac can run.

## [0.8.0] - 2026-12-21

`wrangle atspi` reads and presses the controls of a Linux app by name, over ssh, even when the app is on
a hidden workspace.

### Linux apps (`wrangle atspi`, pi `atspi` tool)
- `apps`, `enable`, `observe APP`, `press REF` and `set-text REF TEXT`, through the desktop's
  accessibility bus (AT-SPI). The guest needs `python-gobject` and `at-spi2-core`; nothing is installed or
  left running there. `WRANGLE_ATSPI_SSH` is the ssh command that reaches it, two hops included.
- Every action is judged by reading the app again, never by what the app reported: exit 0 is confirmed,
  1 is delivered but not confirmed, 3 is a stale ref. A clock ticking by itself is no proof.
- A ref is the element itself: it keeps its number while the element lives, and an action refuses one that
  is gone, renamed, hidden or disabled.
- Closed menus are readable (`observe --all`), and an item such as `"Data > Sort Ascending"` can be pressed
  without opening anything.
- `at X,Y` marks where an element is on the screen, for a `wrangle vnc click` on what has no press.
- Password fields are never read, and keys and tokens in any text are masked.
- In pi, the `atspi` tool offers all of this when `WRANGLE_ATSPI_SSH` is set. On six office tasks, an agent
  with `vnc` and `atspi` was about 10% faster than with `vnc` alone (three runs each, all tasks passed).

### Known limits
- The `atspi` tool has no approval step. It tells the agent to ask before anything consequential, but
  nothing enforces that; the `vnc` tool is the same.
- Tested only on Omarchy (Hyprland), with GTK3, GTK4, Qt, Chromium and Electron windows. Window titles,
  workspaces and screen points come from Hyprland; reading, pressing and setting text should work on other
  desktops, but that is untried.
- Chromium and Electron must be started with `--force-renderer-accessibility`, and their text fields take
  no `set-text`. GTK4 check boxes offer no press. Use `wrangle vnc` for these.
- LibreOffice: picking an item from a drop-down may not work (use the keyboard), and pressing a top menu
  can open another one, which is reported as not confirmed. Pressing a menu's item directly works.

### Bench
- `--suite quick` runs six OSWorld office tasks on the Omarchy VM in about five minutes, scored by
  OSWorld's own checkers and compared task by task with the last run (`--against`, `--compare`,
  `--repeat`, `--tools vnc,atspi`). `bench/osworld/setup` fetches what it needs.
- Transcripts keep each message once, a fifth of the size or less (pi repeats every screenshot).

## [0.7.1] - 2026-12-21

`wrangle vnc` now works properly on Linux guests, types emoji, takes close-ups and sends much
shorter replies.

### VNC surface (`wrangle vnc`, pi `vnc` tool)
- Linux guests (QEMU and other servers used without `--username`): input is paced, Shift is held
  for capitals and shifted symbols, and accented letters are pasted. Sent back to back, QEMU dropped
  events: "aB9 test" arrived as "a st" and clicks were lost.
- `type` handles any text: emoji and symbols outside the keyboard's range are set on the guest
  clipboard and pasted (`cmd+v` on a macOS guest, else `ctrl+v`; `--paste-key` overrides, `--paste`
  pastes the whole text). The clipboard is set with `WRANGLE_VNC_CLIPBOARD_CMD` (a host command that
  gets the text on stdin), else the Extended Clipboard encoding (UTF-8) when the server offers it,
  else Latin-1 cut text. macOS Screen Sharing ignores clipboard messages, so a macOS guest needs the
  command (for Tart, `tart exec -i VM env LANG=en_US.UTF-8 pbcopy`). The previous guest clipboard is
  not restored.
- `screenshot --ref N | --region X,Y,W,H [--scale F]` takes a close-up: the ref's box (padded 16 px)
  or the region, enlarged up to 4x (to about 1400 px on the long side). The pi tool takes `ref`,
  `region` and `scale`, and its guidance prefers this to zooming the page.
- `--brief` on an input command's `--observe` lists only the refs that are new or changed plus those
  near the input point, 40 at most, with a header that counts them (about 100 refs down to 20 on the
  Password Game). The full state is still saved, so every ref stays clickable. The pi tool uses it by
  default.
- `--match RE` on an input command's `--observe` lists only refs whose text matches, and wins over
  `--brief`. Refs keep their numbers.
- The pi tool's guidance says to edit text fields in place rather than select all and retype.

### Bench
- `--runner stepper-vnc`: the agent gets only the `vnc` tool; the bench opens the page and scores it.
- `--vm qemu:omarchy` runs it on the Omarchy VM on coop (`bench/omarchy_guest.rb`): page and score
  over CDP, clipboard and recording over ssh.
- pi runs under `fnox exec` when the model's provider key is not in the environment.
- `script/tart_vm up [--dir PATH]` starts the Tart guest with the repo shared, and
  `script/worktree_done PATH` keeps a worktree's transcripts and videos before removing it.

## [0.7.0] - 2026-12-21

Wrangle can now drive any VM over VNC (Linux desktops and macOS guests) with no browser or
accessibility API in the guest: it reads the screen with on-device OCR, an icon detector and a
local grounding model, and a persistent session keeps each action to a few seconds.

### VNC surface (`wrangle vnc`, pi `vnc` tool)
- `wrangle vnc`: a headless RFB/VNC client for any VM (vendored BotsunVNC, built and cached on
  first use). `observe` OCRs the remote screen into numbered refs (`--match`, `--min-confidence`,
  `--shot` for an annotated image); `screenshot`, `click` (x/y or `--ref`), `type`, `key`,
  `scroll` and `drag`; VNC password auth via `--password-file`. The pi `vnc` tool wraps it and
  never shows the endpoint or password to the model.
- macOS guests: `--username` / `WRANGLE_VNC_USERNAME` signs in to Screen Sharing (Apple DH auth).
  Input waits out the guest's first ~3 s (`WRANGLE_VNC_INPUT_DELAY`), sessions are spaced 1.5 s
  apart, and a session that closes before any input is retried once.
- Hybrid observe: an optional icon detector (`WRANGLE_VNC_DETECTOR`, `vnc/detector/detect.py`,
  MIT-licensed OmniParser `icon_detect_v3` weights) adds `[icon]` refs beside the OCR text (macOS
  5 → 51 refs, an Omarchy desktop 10 → 45). The detector runs as a resident server on a Unix
  socket, exits after 15 idle minutes (`WRANGLE_VNC_DETECTOR_IDLE`), and runs alongside Vision:
  a warm observe takes about 0.6 s on a 1920 px screen and 2 s on a 3200 px Mac screen.
  `WRANGLE_VNC_TIMING=1` prints a breakdown.
- `wrangle vnc ground DESCRIPTION [--shot] [--click]` asks a local GUI-grounding model behind an
  OpenAI-compatible URL (`WRANGLE_VNC_GROUNDER`; default model `mlx-community/Holo-3.1-4B-4bit`,
  sent at 1280 px, `WRANGLE_VNC_GROUNDER_WIDTH`) where a control with no text is. It prints the
  point, the ref it landed on and an `answer: click ref N` line, and saves refs for `click --ref`.
  Setup notes: `vnc/grounder/README.md`.
- Escalation (`--escalate auto|always|never`, default auto): with `WRANGLE_VNC_GROUNDER_ESCALATE`
  set (default model `mlx-community/Holo4-35B-A3B-4bit`, sent at 1600 px,
  `WRANGLE_VNC_GROUNDER_ESCALATE_WIDTH`), the first point is kept only when it lands on text that
  matches the description; an `[icon]` box, no ref or other text escalates. On 59 targets the
  4B scored 84.7% (0.7 s on an M5 Pro) and the 35B 94.9% at 1600 px (1.7 s).
- Input commands accept `--observe` to read the screen in the same connection after the input;
  the pi tool uses it, so a click and its fresh refs no longer cost a second session.
- `wrangle vnc session start|stop|status`: a persistent session holding one connection behind a
  user-only Unix socket (exits after `WRANGLE_VNC_SESSION_IDLE` seconds, default 600). Other
  commands forward to it when it is running; the pi tool starts it on its first call
  (`WRANGLE_VNC_SESSION=0` turns it off). On a macOS guest a key press went from 4.2 s to 0.8 s
  and a click with fresh refs from about 12 s to 3.7 s.
- Linux driver plan and VM notes: `docs/plans/linux-driver.md`.

### Safari, desktop and tools
- safari tool: `WRANGLE_CDP=host:port` (or a Unix socket) points every session at a Chromium over
  the DevTools protocol, for example in a Linux VM; `windows`, `attach` and `place` refuse there so
  an agent never reaches the host's Safari.
- `wrangle color` and the safari tool's `color` action read hex colors: computed CSS plus masked
  screenshot pixels for a ref, or pixels for a window region.
- Safari scrolls half a screen by default (`act --amount 0.1–5`), and `steps` can return up to
  eight masked close-ups or window shots as one labelled contact sheet.
- Desktop SET_TEXT accepts line breaks and tabs; other control characters are still refused.
- Tool habits in the guidance: check anything that needs upkeep every few actions, verify edits
  with `text` before screenshots, and look up the general idea after about five failed tries.

### Bench
- `--learn N` carries TextEdit notes across attempts (as an "Attempt N" history) and reports the
  best result; `--assisted` (implied by `--learn`) lets the agent look up a rule after five tries
  or three minutes and records "assisted at rule N". Fair-play runs are unchanged.
- Password Game scoring counts rules only from the game's own session and falls back to the
  game's window when the runner's session is unreadable.
- `script/tart_vm up` boots the bench VM (`--name`, default `wrangle-bench`) headless with the repo
  shared as `wrangle:<repo root>` (`--dir PATH` overrides), so the guest sees
  `/Volumes/My Shared Files/wrangle`. A running VM is checked from the guest and only stopped and
  rebooted when the share is missing; otherwise nothing changes. It waits until `tart exec`
  answers, `who` shows a console user and the share is visible, reports the guest IP, and never
  clones, resets or deletes VMs.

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
