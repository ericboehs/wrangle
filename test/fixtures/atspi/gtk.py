"""The AT-SPI acceptance fixture for GTK: `gtk.py 3.0` or `gtk.py 4.0`."""
import sys

import gi

VERSION = sys.argv[1]
gi.require_version("Gtk", VERSION)
from gi.repository import GLib, Gtk  # noqa: E402

FOUR = VERSION == "4.0"


def build(window):
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
    window.set_child(box) if FOUR else window.add(box)
    add = box.append if FOUR else (lambda widget: box.pack_start(widget, False, False, 0))
    count, clock = Gtk.Label(label="count 0"), Gtk.Label(label="tick 0")
    state = {"count": 0, "tick": 0}

    def bump(*_):
        state["count"] += 1
        count.set_text("count %d" % state["count"])

    def tick():
        state["tick"] += 1
        clock.set_text("tick %d" % state["tick"])
        return True

    def button(label, clicked):
        widget = Gtk.Button(label=label)
        widget.connect("clicked", clicked)
        add(widget)
        return widget

    def field(name, **options):
        widget = Gtk.Entry(**options)
        if FOUR:
            widget.update_property([Gtk.AccessibleProperty.LABEL], [name])
        else:
            widget.get_accessible().set_name(name)
        add(widget)
        return widget

    add(count)
    add(clock)
    button("Add one", bump)
    button("Do nothing", lambda *_: None)
    button("Remove me", lambda widget: box.remove(widget))
    button("Twin", lambda *_: None)
    button("Twin", lambda *_: None)
    add(Gtk.CheckButton(label="Option"))
    field("Field")
    picked = Gtk.Label(label="Picked: Alpha")
    add(picked)
    if FOUR:
        choice = Gtk.DropDown.new_from_strings(["Alpha", "Beta", "Gamma"])
        choice.update_property([Gtk.AccessibleProperty.LABEL], ["Choice"])
        choice.connect("notify::selected", lambda w, _: picked.set_text("Picked: %s" % w.get_selected_item().get_string()))
    else:
        choice = Gtk.ComboBoxText()
        for item in ("Alpha", "Beta", "Gamma"):
            choice.append_text(item)
        choice.set_active(0)
        choice.get_accessible().set_name("Choice")
        choice.connect("changed", lambda w: picked.set_text("Picked: %s" % w.get_active_text()))
    add(choice)
    upper = field("Shout")
    upper.connect("changed", lambda w: GLib.idle_add(lambda: w.get_text() != w.get_text().upper() and w.set_text(w.get_text().upper()) and False))
    secret = field("Password", visibility=False)
    secret.set_text("hunter2-not-real")
    GLib.timeout_add(100, tick)
    window.set_title("atspi-gtk" + VERSION[0])


if FOUR:
    application = Gtk.Application(application_id="wrangle.atspi.gtk4")

    def activate(app):
        window = Gtk.ApplicationWindow(application=app)
        build(window)
        window.present()

    application.connect("activate", activate)
    application.run([])
else:
    window = Gtk.Window()
    build(window)
    window.show_all()
    Gtk.main()
