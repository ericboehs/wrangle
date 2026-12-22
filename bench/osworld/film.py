"""Films a quick-suite run: the guest's screen beside what the agent is doing, drawn afterwards so that
nothing on the guest, and no score, depends on it.

  film.py record DIR           JPEG frames on stdin, stored with the time each one arrived
  film.py render DIR OUT.mp4   DIR also holds events.jsonl, written by quick_suite.rb

Setting up and grading are cut. The rest runs at its real speed, or just fast enough to keep the film within
LONGEST, which the film then says; its clock always shows the task's real time.
"""
import bisect
import io
import json
import math
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ProcessPoolExecutor

FPS = 24
WIDTH, HEIGHT = 1920, 1080
SCREEN = (24, 24, 1440, 810)  # x, y, width, height of the guest's screen
SIDE = (1488, 24, 408, 1032)
STRIP = (24, 858, 1440, 198)
TITLE_SECONDS, RESULT_SECONDS = 2.2, 2.0
LONGEST = 9.8 * 60
NAVY, PANEL, EDGE = (6, 11, 38), (14, 23, 66), (38, 54, 122)
WHITE, SOFT, DIM = (244, 246, 255), (176, 188, 226), (112, 126, 176)
GOLD, BLUE, GREEN, RED, TEAL = (246, 184, 58), (40, 148, 255), (58, 201, 116), (244, 88, 78), (64, 206, 200)
ICON = pathlib.Path(__file__).resolve().parents[2] / "docs/images/icon.png"
FONTS = {"regular": ["/Library/Fonts/SF-Pro-Text-Regular.otf", "/System/Library/Fonts/HelveticaNeue.ttc"],
         "bold": ["/Library/Fonts/SF-Pro-Text-Bold.otf", "/System/Library/Fonts/HelveticaNeue.ttc"],
         "mono": ["/System/Library/Fonts/SFNSMono.ttf", "/System/Library/Fonts/Menlo.ttc"]}


# --- recording -------------------------------------------------------------------------------------

def record(folder):
    """A JPEG ends at FF D9, which cannot occur inside its data, so the stream splits itself."""
    folder = pathlib.Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    pending = b""
    with open(folder / "frames.mjpeg", "wb") as frames, open(folder / "frames.idx", "w") as index:
        while True:
            chunk = sys.stdin.buffer.read1(1 << 20)
            if not chunk:
                return
            pending += chunk
            while (end := pending.find(b"\xff\xd9")) >= 0:
                frame, pending = pending[:end + 2], pending[end + 2:]
                index.write("%.3f %d %d\n" % (time.time(), frames.tell(), len(frame)))
                index.flush()
                frames.write(frame)


# --- what happened ---------------------------------------------------------------------------------

def load_events(folder):
    return [json.loads(line) for line in open(pathlib.Path(folder) / "events.jsonl") if line.strip()]


def labels_in(reply):
    """ref -> its words, from a vnc or an atspi reply."""
    found = {}
    for line in reply.splitlines():
        vnc = re.match(r'\s*(\d+)\s+"(.*)"\s+at \d+,\d+ \d+x\d+', line)
        # A tooltip in brackets stands in for a missing name; "(press)" there is what can be done with it.
        atspi = re.match(r'\s*(\d+)\s+([a-z][a-z ]*?)\s{2}(?:"(.*?)"|\((?!press|set-text)(.*?)\)|)', line)
        new = re.match(r"\s*(?:new|changed): (\d+) ([a-z][a-z ]*?) '(.*?)'", line)
        if vnc:
            found[int(vnc[1])] = vnc[2]
        elif atspi:
            found[int(atspi[1])] = atspi[3] or atspi[4] or atspi[2]
        elif new:
            found[int(new[1])] = new[3]
    return found


def sentence(tool, args, labels):
    """One action as a person would say it."""
    action, ref = args.get("action"), args.get("ref")
    if action == "steps":
        return "  ›  ".join(sentence(tool, step, labels) for step in args.get("steps") or [])
    target = labels.get(ref) or args.get("name") or args.get("says")
    target = '"%s"' % target if target else ("#%s" % ref if ref else None)
    if tool == "atspi":
        return {"observe": "Read the app's controls" + (" matching /%s/" % args["match"] if args.get("match") else ""),
                "press": "Press %s" % target, "set_text": 'Set %s to "%s"' % (target, args.get("text", "")),
                "apps": "List the open apps", "enable": "Turn accessibility on"}.get(action, action)
    if action == "click":
        times = {2: "Double-click", 3: "Triple-click"}.get(args.get("count"), "Click")
        button = "Right-click" if args.get("button") == "right" else times
        return "%s %s" % (button, target or "at %s, %s" % (args.get("x"), args.get("y")))
    if action == "type":
        return 'Type "%s"' % args.get("text", "").replace("\\n", " ⏎").replace("\n", " ⏎")
    if action == "key":
        return "Press " + pretty_key(args.get("key", ""))
    return {"observe": "Look at the screen" + (" for /%s/" % args["match"] if args.get("match") else ""),
            "screenshot": "Take a close-up" if ref or args.get("region") else "Take a screenshot",
            "scroll": "Scroll", "drag": "Drag", "ground": "Find: %s" % args.get("description", "")}.get(action, action)


def pretty_key(key):
    return " + ".join(part.capitalize() if len(part) > 1 else part.upper() for part in key.split("+"))


def scenes(events):
    """One scene per task: its actions, clicks and result, with times counted from its start."""
    made, scene, labels = [], None, {}
    for event in events:
        kind = event["kind"]
        if kind == "task":
            scene = dict(event, actions=[], start=event["t"], number=len(made))
            labels = {"vnc": {}, "atspi": {}}
            made.append(scene)
        elif scene is None:
            continue
        elif kind == "tool":
            scene["actions"].append({"at": event["t"] - scene["start"], "tool": event["tool"], "note": None,
                                     "action": event["args"].get("action"), "args": event["args"], "point": None,
                                     "text": sentence(event["tool"], event["args"], labels.get(event["tool"], {}))})
        elif kind == "reply" and scene["actions"]:
            last = scene["actions"][-1]
            last["took"] = event["t"] - scene["start"] - last["at"]
            last["point"] = event.get("point")
            first = event["text"].splitlines()[0] if event["text"] else ""
            if first.startswith(("confirmed", "NOT CONFIRMED")):
                last["note"] = first
            if last["action"] == "observe":
                labels[last["tool"]] = {}
            labels[last["tool"]].update(labels_in(event["text"]))
        elif kind == "played":
            scene["end"] = event["t"] - scene["start"]
        elif kind == "result":
            scene.update(passed=event["passed"], seconds=event["seconds"], check=event["check"])
            scene = None
    return [s for s in made if "passed" in s and "end" in s]


# --- drawing ---------------------------------------------------------------------------------------

class Painter:
    def __init__(self, folder, every, meta):
        from PIL import Image, ImageDraw, ImageFont
        self.Image, self.Draw, self.Font = Image, ImageDraw, ImageFont
        self.folder = pathlib.Path(folder)
        self.every = every
        self.meta = meta
        self.fonts = {}
        self.index = [line.split() for line in open(self.folder / "frames.idx")]
        self.times = [float(row[0]) for row in self.index]
        self.frames = open(self.folder / "frames.mjpeg", "rb")
        self.shown = (None, None)
        self.panels = (None, None)

    def font(self, face, size):
        if (face, size) not in self.fonts:
            path = next(p for p in FONTS[face] if os.path.exists(p))
            index = 1 if face == "bold" and path.endswith(".ttc") else 0
            self.fonts[face, size] = self.Font.truetype(path, size, index=index)
        return self.fonts[face, size]

    def screen(self, when):
        """The guest's screen at a moment: the last frame that had arrived."""
        position = max(bisect.bisect_right(self.times, when) - 1, 0)
        if self.shown[0] != position:
            _, offset, size = self.index[position]
            self.frames.seek(int(offset))
            image = self.Image.open(io.BytesIO(self.frames.read(int(size)))).convert("RGB")
            self.scale = SCREEN[2] / image.width
            self.shown = (position, image.resize(SCREEN[2:], self.Image.LANCZOS))
        return self.shown[1]

    def fit(self, draw, text, font, width):
        if draw.textlength(text, font=font) <= width:
            return text
        while text and draw.textlength(text + "…", font=font) > width:
            text = text[:-1]
        return text.rstrip() + "…"

    def wrap(self, draw, text, font, width, lines):
        rows, row = [], ""
        for word in text.split():
            if draw.textlength((row + " " + word).strip(), font=font) <= width:
                row = (row + " " + word).strip()
            else:
                rows.append(row)
                row = word
        rows.append(row)
        if len(rows) > lines:
            rows = rows[:lines - 1] + [self.fit(draw, " ".join(rows[lines - 1:]), font, width)]
        return rows

    def panel_layer(self, scene, clock, done):
        """Everything but the guest's screen. It changes only with an action or a second, so it is kept."""
        count = sum(1 for a in scene["actions"] if a["at"] <= clock)
        noted = sum(1 for a in scene["actions"] if a["note"] and a["at"] + a.get("took", 0) <= clock)
        latest = scene["actions"][count - 1] if count else None
        thinking = not done and (latest is None or clock > latest["at"] + latest.get("took", 0))
        key = (scene["number"], count, noted, int(clock), done, thinking)
        if self.panels[0] == key:
            return self.panels[1]
        image = self.Image.new("RGB", (WIDTH, HEIGHT), NAVY)
        draw = self.Draw.Draw(image)
        x, y, w, h = SCREEN
        draw.rounded_rectangle((x - 2, y - 2, x + w + 1, y + h + 1), 6, fill=EDGE)
        self.side(image, draw, scene, clock, count, done)
        self.strip(draw, scene, clock, count)
        if thinking:
            draw.text((STRIP[0] + STRIP[2] - 24, STRIP[1] + 18), "thinking…", font=self.font("regular", 18), fill=GOLD, anchor="ra")
        self.panels = (key, image)
        return image

    def side(self, image, draw, scene, clock, count, done):
        x, y, w, h = SIDE
        draw.rounded_rectangle((x, y, x + w, y + h), 18, fill=PANEL, outline=EDGE)
        icon = self.Image.open(ICON).convert("RGBA").resize((84, 84), self.Image.LANCZOS)
        image.paste(icon, (x + 18, y + 18), icon)
        draw.text((x + 114, y + 22), "wrangle", font=self.font("bold", 34), fill=WHITE)
        draw.text((x + 114, y + 66), "OSWorld office tasks", font=self.font("regular", 19), fill=SOFT)
        top = y + 122
        facts = [("Model", self.meta["model"]), ("Tools", self.meta["tools"])]
        if self.meta["speed"] > 1:
            facts.append(("Film", "%g× speed, clock is real time" % self.meta["speed"]))
        for name, value in facts:
            draw.text((x + 24, top), name, font=self.font("regular", 18), fill=DIM)
            draw.text((x + 96, top), self.fit(draw, value, self.font("regular", 18), w - 116),
                      font=self.font("regular", 18), fill=WHITE)
            top += 28
        top += 14
        half = (w - 60) // 2
        for left, name, value in ((x + 24, "TIME", "%d:%02d" % divmod(int(clock), 60)), (x + 36 + half, "TOOL CALLS", str(count))):
            draw.rounded_rectangle((left, top, left + half, top + 104), 12, fill=NAVY)
            draw.text((left + 16, top + 12), name, font=self.font("bold", 15), fill=DIM)
            draw.text((left + 16, top + 34), value, font=self.font("bold", 50), fill=GOLD if name == "TIME" else WHITE)
        top += 130
        for run in sorted({s["try"] for s in self.every}):
            draw.text((x + 24, top), "RUN %d" % run, font=self.font("bold", 16), fill=DIM)
            top += 28
            for other in (s for s in self.every if s["try"] == run):
                self.task_row(draw, other, scene, done, x, top, w)
                top += 44
            top += 12
        finished = [s for s in self.every if s["number"] < scene["number"] or (done and s["number"] == scene["number"])]
        passed = sum(s["passed"] for s in finished)
        if not finished:
            return
        draw.text((x + 24, y + h - 46), "%d of %d passed" % (passed, len(finished)), font=self.font("bold", 24),
                  fill=GREEN if passed == len(finished) else WHITE)

    def task_row(self, draw, other, scene, done, x, top, w):
        current = other["number"] == scene["number"]
        over = other["number"] < scene["number"] or (current and done)
        if current:
            draw.rounded_rectangle((x + 12, top - 6, x + w - 12, top + 34), 9, fill=(30, 45, 112))
        colour = (GREEN if other["passed"] else RED) if over else GOLD if current else DIM
        middle = (x + 34, top + 14)
        if over and other["passed"]:
            draw.line([(middle[0] - 8, middle[1]), (middle[0] - 2, middle[1] + 7), (middle[0] + 9, middle[1] - 7)], fill=colour, width=4)
        elif over:
            for sign in (1, -1):
                draw.line([(middle[0] - 7, middle[1] - 7 * sign), (middle[0] + 7, middle[1] + 7 * sign)], fill=colour, width=4)
        else:
            draw.ellipse((middle[0] - 6, middle[1] - 6, middle[0] + 6, middle[1] + 6), fill=colour if current else None, outline=colour, width=2)
        seconds = "%d s" % round(other["seconds"]) if over else ""
        room = w - 76 - (70 if seconds else 0)
        draw.text((x + 56, top + 3), self.fit(draw, other["title"], self.font("regular", 19), room),
                  font=self.font("regular", 19), fill=WHITE if current or over else SOFT)
        draw.text((x + w - 26, top + 3), seconds, font=self.font("bold", 19), fill=colour, anchor="ra")

    def strip(self, draw, scene, clock, count):
        x, y, w, h = STRIP
        draw.rounded_rectangle((x, y, x + w, y + h), 18, fill=PANEL, outline=EDGE)
        left = 560
        draw.text((x + 24, y + 18), "TASK · %s" % scene["app"].upper(), font=self.font("bold", 16), fill=GOLD)
        for i, row in enumerate(self.wrap(draw, scene["instruction"], self.font("regular", 21), left - 40, 5)):
            draw.text((x + 24, y + 46 + i * 28), row, font=self.font("regular", 21), fill=WHITE)
        draw.line((x + left + 8, y + 20, x + left + 8, y + h - 20), fill=EDGE, width=2)
        for i, action in enumerate(reversed(scene["actions"][max(count - 4, 0):count])):
            top = y + h - 44 - i * 42
            latest = i == 0
            badge = TEAL if action["tool"] == "atspi" else BLUE
            draw.rounded_rectangle((x + left + 28, top, x + left + 100, top + 28), 7, fill=badge if latest else None, outline=badge, width=2)
            draw.text((x + left + 64, top + 14), action["tool"], font=self.font("bold", 17), fill=NAVY if latest else badge, anchor="mm")
            note = action["note"] if action["at"] + action.get("took", 0) <= clock else None
            good = note and note.startswith("confirmed")
            tail = ("confirmed" if good else "not confirmed") if note else ""
            space = w - left - 140 - (150 if tail else 0)
            draw.text((x + left + 114, top + 1), self.fit(draw, action["text"], self.font("regular", 21), space),
                      font=self.font("regular", 21), fill=WHITE if latest else DIM)
            draw.text((x + w - 24, top + 2), tail, font=self.font("bold", 18), fill=GREEN if good else GOLD, anchor="ra")

    def marks(self, image, scene, clock):
        """A ring where it clicked, and what it typed or pressed, over the guest's screen."""
        draw = self.Draw.Draw(image, "RGBA")
        for action in scene["actions"]:
            since = clock - action["at"]
            if since < 0 or since > 6:
                continue
            if action["action"] == "click" and action["point"] and 0.25 <= since <= 1.15:
                grown = (since - 0.25) / 0.9
                cx, cy = (SCREEN[i] + action["point"][i] * self.scale for i in (0, 1))
                for radius, strength in ((10 + 34 * grown, 1 - grown), (7, 1 - grown * 0.6)):
                    box = (cx - radius, cy - radius, cx + radius, cy + radius)
                    draw.ellipse(box, outline=GOLD + (int(255 * strength),), width=4,
                                 fill=GOLD + (int(170 * strength),) if radius == 7 else None)
            if action["action"] in ("type", "key", "press", "set_text", "steps") and since <= max(action.get("took", 1), 1.1):
                self.pill(draw, action, min(1, since / 0.12))

    def pill(self, draw, action, strength):
        font = self.font("bold", 26)
        text = self.fit(draw, action["text"], font, SCREEN[2] - 240)
        w = draw.textlength(text, font=font) + 56
        cx, bottom = SCREEN[0] + SCREEN[2] / 2, SCREEN[1] + SCREEN[3] - 40
        edge = TEAL if action["tool"] == "atspi" else GOLD
        draw.rounded_rectangle((cx - w / 2, bottom - 54, cx + w / 2, bottom), 27, fill=NAVY + (int(232 * strength),),
                               outline=edge + (int(255 * strength),), width=3)
        draw.text((cx, bottom - 27), text, font=font, fill=WHITE + (int(255 * strength),), anchor="mm")

    def card(self, image, big, small, colour, strength):
        """Words over a dimmed screen: the task before it starts, the score after it ends."""
        x, y, w, h = SCREEN
        draw = self.Draw.Draw(image, "RGBA")
        draw.rectangle((x, y, x + w, y + h), fill=NAVY + (int(205 * strength),))
        fade = (int(255 * strength),)
        draw.text((x + w / 2, y + h / 2 - 50), big, font=self.font("bold", 64), fill=colour + fade, anchor="mm")
        for i, row in enumerate(self.wrap(draw, small, self.font("regular", 30), w - 320, 4)):
            draw.text((x + w / 2, y + h / 2 + 24 + i * 42), row, font=self.font("regular", 30), fill=WHITE + fade, anchor="mm")

    def frame(self, scene, moment):
        """The picture `moment` seconds into a scene that starts with its title card."""
        played = scene["end"] / self.meta["speed"]
        clock = min(max(moment - TITLE_SECONDS, 0) * self.meta["speed"], scene["end"])
        done = moment >= TITLE_SECONDS + played
        image = self.panel_layer(scene, clock, done).copy()
        image.paste(self.screen(scene["start"] + clock), SCREEN[:2])
        if moment < TITLE_SECONDS:
            self.card(image, scene["title"], scene["instruction"], GOLD, min(1, (TITLE_SECONDS - moment) / 0.35))
        elif done:
            strength = min(1, (moment - TITLE_SECONDS - played) / 0.3)
            actions = len(scene["actions"])
            self.card(image, "PASS" if scene["passed"] else "FAIL",
                      "%d s, %d tool calls · scored by OSWorld's checker" % (round(scene["seconds"]), actions),
                      GREEN if scene["passed"] else RED, strength)
        else:
            self.marks(image, scene, clock)
        return image


def length(scene, speed):
    return TITLE_SECONDS + scene["end"] / speed + RESULT_SECONDS


def speed_for(every, longest=LONGEST):
    """Real speed if it fits, else the least twentieth more that does."""
    cards = len(every) * (TITLE_SECONDS + RESULT_SECONDS)
    needed = sum(scene["end"] for scene in every) / max(longest - cards, 1)
    return max(1.0, math.ceil(needed * 20 - 1e-9) / 20)


def render_scene(job):
    folder, every, meta, number, out = job
    painter = Painter(folder, every, meta)
    scene = every[number]
    encoder = subprocess.Popen(
        ["ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", "%dx%d" % (WIDTH, HEIGHT),
         "-r", str(FPS), "-i", "-", "-c:v", "libx264", "-preset", "medium", "-crf", "21", "-pix_fmt", "yuv420p", out],
        stdin=subprocess.PIPE)
    for i in range(math.ceil(length(scene, meta["speed"]) * FPS)):
        encoder.stdin.write(painter.frame(scene, i / FPS).tobytes())
    encoder.stdin.close()
    if encoder.wait():
        raise RuntimeError("ffmpeg failed on %s" % scene["id"])
    return out


def render(folder, out):
    events = load_events(folder)
    meta = next(e for e in events if e["kind"] == "run")
    every = scenes(events)
    for number, scene in enumerate(every):
        scene["number"] = number
    meta["speed"] = speed_for(every)
    with tempfile.TemporaryDirectory() as parts:
        jobs = [(folder, every, meta, n, os.path.join(parts, "%03d.mp4" % n)) for n in range(len(every))]
        with ProcessPoolExecutor(max_workers=max((os.cpu_count() or 4) // 3, 2)) as pool:
            made = list(pool.map(render_scene, jobs))
        listing = os.path.join(parts, "list.txt")
        pathlib.Path(listing).write_text("".join("file '%s'\n" % part for part in made))
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "concat", "-safe", "0", "-i", listing,
                        "-c", "copy", "-movflags", "+faststart", out], check=True)
    print("%s  %.1f min at %g× speed" % (out, sum(length(s, meta["speed"]) for s in every) / 60, meta["speed"]))


if __name__ == "__main__":
    {"record": record, "render": render}[sys.argv[1]](*sys.argv[2:])
