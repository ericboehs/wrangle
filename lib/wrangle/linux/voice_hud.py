"""Wrangle Voice's panel on a Wayland desktop: a layer-shell card at the top of the screen.

Run by lib/wrangle/voice_hud.rb with LD_PRELOAD=libgtk4-layer-shell.so. Reads one JSON object a line on stdin:
  {"show": {"style": "listening|working|ask|done|failure", "title": ..., "detail": ..., "hint": ...}}
  {"hide": N}      answered with "hidden N" on stdout once the card is off the screen
and writes "ready" once it can show. It never takes the keyboard and lets every click through: it is wrangle's
own surface, not a notification, so the app being driven keeps the keyboard and its window stays readable.
The words come from wrangle; the style (the badge) is chosen by wrangle, never by what was heard.
"""

import argparse
import json
import math
import os
import pathlib
import socket
import struct
import sys
import threading
import time

BADGES = {"listening": "●", "working": "…", "ask": "?", "done": "✓", "failure": "!"}
# The Mac panel's colours, when no Omarchy theme is found.
FALLBACK = {
    "background": "#1e1e2e", "foreground": "#cdd6f4", "muted": "#9399b2", "accent": "#89b4fa",
    "listening": "#f5579b", "working": "#89b4fa", "ask": "#fab387", "done": "#a6e3a1", "failure": "#f38ba8",
}
ROLES = {"listening": "magenta", "working": "blue", "ask": "yellow", "done": "green", "failure": "red"}
BRIEF_LINES = 8
BRIEF_CHARS = 500
RECORD = struct.Struct("<Ifff")  # voxtype's audio.sock: sequence, lowest and highest sample, level in dBFS


def brief(text, lines=BRIEF_LINES, chars=BRIEF_CHARS):
    """A panel holds a few lines: a long error must not cover the screen."""
    kept = "\n".join(text.split("\n")[:lines])[:chars]
    return kept + " …" if len(kept) < len(text) else kept


def width(text, most=52):
    """Characters a label is wide: its longest line, up to the panel's width."""
    return min(max((len(line) for line in text.split("\n")), default=0), most)


def level(dbfs):
    """0 for silence, 1 for a loud voice."""
    if not math.isfinite(dbfs):
        return 0.0
    return max(0.0, min(1.0, (dbfs + 60.0) / 45.0))


def read_colors(path):
    """The flat `key = "#rrggbb"` lines of an Omarchy colors.toml."""
    colors = {}
    try:
        text = pathlib.Path(path).read_text()
    except OSError:
        return colors
    for line in text.splitlines():
        key, sep, value = line.partition("=")
        value = value.strip().strip('"')
        if sep and value.startswith("#") and len(value) in (7, 9):
            colors[key.strip()] = value[:7]
    return colors


def theme_colors(home=None):
    """The current Omarchy theme's colours over the fallback ones."""
    home = pathlib.Path(home or os.path.expanduser("~"))
    state = home / ".local/state/omarchy/current"
    candidates = [state / "theme/colors.toml", home / ".config/omarchy/current/theme/colors.toml"]
    try:
        name = (state / "theme.name").read_text().strip()
        candidates += [home / ".config/omarchy/themes" / name / "colors.toml",
                       pathlib.Path("/usr/share/omarchy/themes") / name / "colors.toml"]
    except OSError:
        pass
    found = next((read_colors(p) for p in candidates if p.is_file()), {})
    colors = dict(FALLBACK)
    for role in ("background", "foreground", "accent"):
        colors[role] = found.get(role, colors[role])
    colors["muted"] = found.get("light_foreground", found.get("dark_foreground", colors["muted"]))
    for style, role in ROLES.items():
        colors[style] = found.get(role, colors[style])
    return colors


def css(colors):
    badges = "".join(f".badge.{style} {{ background: {colors[style]}; }}\n" for style in BADGES)
    return f"""
window {{ background: transparent; }}
.card {{ background: {colors['background']}; border-radius: 22px; padding: 14px 22px 14px 14px;
         border: 1px solid alpha({colors['accent']}, 0.45); box-shadow: 0 6px 18px alpha(black, 0.35);
         margin: 6px 18px 18px 18px; }}
.card.hidden {{ opacity: 0; }}
.title {{ color: {colors['foreground']}; font-size: 16px; font-weight: 600; }}
.detail {{ color: {colors['muted']}; font-size: 13px; }}
.hint {{ color: {colors['muted']}; font-size: 11px; font-weight: 500; }}
.badge {{ border-radius: 10px; min-width: 20px; min-height: 20px; color: white; font-size: 11px; font-weight: 800; }}
{badges}"""


def parse(line):
    """One message, or None for a line that is not one."""
    try:
        message = json.loads(line)
    except ValueError:
        return None
    if not isinstance(message, dict):
        return None
    if isinstance(message.get("show"), dict):
        show = message["show"]
        style = show.get("style") if show.get("style") in BADGES else "failure"
        return ("show", style, *(brief(str(show.get(k) or "")) for k in ("title", "detail", "hint")))
    if "hide" in message:
        return ("hide", message["hide"])
    return None


class Panel:
    TEXT_WIDTH = 400

    def __init__(self, levels):
        import gi

        gi.require_version("Gtk", "4.0")
        gi.require_version("Gtk4LayerShell", "1.0")
        from gi.repository import Gdk, GLib, Gtk
        from gi.repository import Gtk4LayerShell as Layer

        self.Gtk, self.GLib = Gtk, GLib
        self.levels = levels
        self.heard = [0.0] * 5
        self.style = None
        self.app = Gtk.Application(application_id=None)
        self.app.connect("activate", self.activate)
        self.Layer, self.Gdk = Layer, Gdk

    def run(self):
        self.app.run([])

    def activate(self, app):
        Gtk, Layer = self.Gtk, self.Layer
        colors = theme_colors()
        self.pink = self.Gdk.RGBA()
        self.pink.parse(colors["listening"])
        provider = Gtk.CssProvider()
        provider.load_from_string(css(colors))
        Gtk.StyleContext.add_provider_for_display(self.Gdk.Display.get_default(), provider,
                                                  Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        self.window = window = Gtk.Window(application=app)
        window.set_decorated(False)
        Layer.init_for_window(window)
        Layer.set_namespace(window, "wrangle-voice")
        Layer.set_layer(window, Layer.Layer.OVERLAY)
        Layer.set_anchor(window, Layer.Edge.TOP, True)
        Layer.set_margin(window, Layer.Edge.TOP, 4)
        # Never the keyboard; under the bar, which keeps its own space.
        Layer.set_keyboard_mode(window, Layer.KeyboardMode.NONE)

        self.card = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=14)
        self.card.add_css_class("card")
        self.card.append(self.emblem())
        text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3)
        text.set_valign(Gtk.Align.CENTER)
        self.title, self.detail, self.hint = (self.label(name) for name in ("title", "detail", "hint"))
        for label in (self.title, self.detail, self.hint):
            text.append(label)
        self.hint.set_margin_top(5)
        self.card.append(text)
        self.meter = Gtk.DrawingArea()
        self.meter.set_content_width(9 * 6 - 3)
        self.meter.set_content_height(30)
        self.meter.set_valign(Gtk.Align.CENTER)
        self.meter.set_draw_func(self.draw_meter)
        self.card.append(self.meter)
        window.set_child(self.card)
        window.connect("realize", self.click_through)
        app.hold()
        threading.Thread(target=self.read_input, daemon=True).start()
        if self.levels:
            threading.Thread(target=self.read_levels, daemon=True).start()
        print("ready", flush=True)

    def emblem(self):
        Gtk = self.Gtk
        overlay = Gtk.Overlay()
        # The Mac panel's mark: the wrangle base with its hat over it.
        pictures = pathlib.Path(__file__).resolve().parents[3] / "voice"
        mark = pictures / "HudBase.png"
        if mark.is_file():
            overlay.set_child(self.picture(mark))
            if (pictures / "HudHat.png").is_file():
                overlay.add_overlay(self.picture(pictures / "HudHat.png"))
        else:
            spacer = Gtk.Box()
            spacer.set_size_request(46, 46)
            overlay.set_child(spacer)
        self.badge = Gtk.Label(label="")
        self.badge.add_css_class("badge")
        self.badge.set_halign(Gtk.Align.END)
        self.badge.set_valign(Gtk.Align.END)
        overlay.add_overlay(self.badge)
        overlay.set_size_request(50, 50)
        overlay.set_valign(Gtk.Align.CENTER)
        return overlay

    def picture(self, path):
        picture = self.Gtk.Picture.new_for_filename(str(path))
        picture.set_size_request(46, 46)
        picture.set_can_shrink(True)
        picture.set_halign(self.Gtk.Align.START)
        picture.set_valign(self.Gtk.Align.START)
        return picture

    def label(self, name):
        label = self.Gtk.Label(xalign=0)
        label.add_css_class(name)
        label.set_wrap(True)
        label.set_max_width_chars(48)
        label.set_size_request(240, -1)
        return label

    def click_through(self, window):
        import cairo

        window.get_surface().set_input_region(cairo.Region())

    def read_input(self):
        for line in sys.stdin:
            message = parse(line)
            if message:
                self.GLib.idle_add(self.apply, message)
        self.GLib.idle_add(self.app.quit)

    def apply(self, message):
        if message[0] == "show":
            self.show(*message[1:])
        else:
            self.hide(message[1])
        return False

    def show(self, style, title, detail, hint):
        # A wrapped label is as narrow as it may be: give a long text the panel's width, as the Mac one has.
        for label, text in ((self.title, title), (self.detail, detail)):
            label.set_width_chars(width(text))
        self.title.set_text(title)
        self.detail.set_text(detail)
        self.detail.set_visible(bool(detail))
        self.hint.set_text(hint)
        self.hint.set_visible(bool(hint))
        if self.style:
            self.badge.remove_css_class(self.style)
        self.style = style
        self.badge.add_css_class(style)
        self.badge.set_text(BADGES[style])
        self.meter.set_visible(style == "listening")
        self.heard = [0.0] * len(self.heard)
        self.card.remove_css_class("hidden")
        self.window.set_default_size(1, 1)
        self.window.set_visible(True)

    def hide(self, number):
        # Clear first, so no fading copy of the card is left in a picture taken next.
        self.card.add_css_class("hidden")

        def said():
            print(f"hidden {number}", flush=True)
            return False

        def gone():
            self.window.set_visible(False)
            self.GLib.timeout_add(120, said)
            return False

        self.GLib.timeout_add(60, gone)

    def draw_meter(self, area, cr, width, height):
        if self.style != "listening":
            return
        cr.set_source_rgba(self.pink.red, self.pink.green, self.pink.blue, 1)
        middle = 4
        for bar in range(9):
            tall = max(3.0, self.heard[abs(bar - middle)] * height)
            x, y, w, r = bar * 6, (height - tall) / 2, 3, 1.5
            cr.new_sub_path()
            cr.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
            cr.arc(x + w - r, y + r, r, 1.5 * math.pi, 2 * math.pi)
            cr.arc(x + w - r, y + tall - r, r, 0, 0.5 * math.pi)
            cr.arc(x + r, y + tall - r, r, 0.5 * math.pi, math.pi)
            cr.close_path()
            cr.fill()

    def add_level(self, value):
        # Up with the voice at once, down more gently; the newest in the middle, older ones spreading out.
        self.heard = [max(value, self.heard[0] * 0.7)] + self.heard[:-1]
        if self.style == "listening":
            self.meter.queue_draw()
        return False

    def read_levels(self):
        while True:
            try:
                with socket.socket(socket.AF_UNIX) as sock:
                    sock.connect(self.levels)
                    buffer = b""
                    while True:
                        data = sock.recv(4096)
                        if not data:
                            break
                        buffer += data
                        while len(buffer) >= RECORD.size:
                            _, _, _, dbfs = RECORD.unpack_from(buffer)
                            buffer = buffer[RECORD.size:]
                            self.GLib.idle_add(self.add_level, level(dbfs))
            except OSError:
                pass
            time.sleep(0.5)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--levels")
    args = parser.parse_args()
    Panel(args.levels).run()


if __name__ == "__main__":
    main()
