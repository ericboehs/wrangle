"""Reads and acts on one Linux app through AT-SPI, inside the guest's desktop session.

`wrangle atspi` sends this file to `python3 -` over ssh followed by one `main(...)` call, so the
guest needs only python-gobject and at-spi2-core, and nothing is installed there. It prints one
line: MARKER and a JSON reply.

What the toolkits taught (docs/plans/linux-driver.md, "AT-SPI probe on Omarchy"):
- An action's return value proves nothing, so every action is judged by reading the tree again.
- AT-SPI's synthetic key and mouse input reports success and does nothing. It is never used here.
- A LibreOffice Calc sheet claims 2147483647 children. Nothing is enumerated without a budget, and
  whatever a budget cuts is reported in `limits` rather than silently missing.
- Chromium on a hidden workspace freezes its tree, and each request shows the state before it: a press
  looks like it did what the previous one did. A hit test first brings the tree up to date.
- A LibreOffice number box or colour field shows text it was given, but uses it only once the focus leaves
  the field. Moving the focus over AT-SPI works, also on a hidden workspace.
- Clocks and progress bars change by themselves. A change there is no proof that a press worked.
"""
import glob
import hashlib
import json
import os
import re
import subprocess
import time

MARKER = "WRANGLE-ATSPI "
MAX_NODES = 4000
MAX_CHILDREN = 250
MAX_CELLS = 400
MAX_DEPTH = 60
READ_SECONDS = 6.0
CONFIRM_SECONDS = 2.0
NAME_SECONDS = 2.0 # how long a name may take to appear
STALE_SECONDS = 1.0 # how long to wait for a new match when only old ones are there after a press
MAX_BATCH = 16
RESTLESS_READS = 3 # changed in this many reads after one press: it moves by itself
NAME_CHARS = 160
TEXT_CHARS = 400
MAX_SET_TEXT = 65536

# Names toolkits give the action a click performs, best first. GTK4 also lists dotted actions
# ("clipboard.cut", "view.zoom-in") on plain labels and panels; those are not presses.
PRESSES = ("click", "press", "toggle", "jump", "open", "check", "uncheck", "select",
           "expand or contract", "expand", "collapse", "activate")
FLIPS = ("check box", "check menu item", "switch", "radio button", "radio menu item", "toggle button")
ON = ("checked", "pressed") # LibreOffice's toggle buttons are "checked", GTK's own are "pressed"
MENUS = ("menu", "menu item", "check menu item", "radio menu item")
TABLES = ("table", "tree table")
PROTECTED = ("password text",)
MASK = set("●•∙*") # GTK4 calls a password field plain "text"; only its bullets give it away


class Refused(Exception):
    """An expected failure: `kind` picks the exit code (stale, usage, unavailable)."""

    def __init__(self, kind, message):
        super().__init__(message)
        self.kind = kind


def session_environment():
    """An ssh login lacks the desktop session's variables."""
    runtime = "/run/user/%d" % os.getuid()
    os.environ.setdefault("XDG_RUNTIME_DIR", runtime)
    os.environ.setdefault("DBUS_SESSION_BUS_ADDRESS", "unix:path=%s/bus" % runtime)
    if "HYPRLAND_INSTANCE_SIGNATURE" not in os.environ:
        found = sorted(glob.glob(runtime + "/hypr/*/"), key=os.path.getmtime)
        if found:
            os.environ["HYPRLAND_INSTANCE_SIGNATURE"] = os.path.basename(found[-1].rstrip("/"))


def load_atspi():
    global Atspi, Gio, GLib
    try:
        import gi
        gi.require_version("Atspi", "2.0")
        from gi.repository import Atspi, Gio, GLib
    except (ImportError, ValueError) as error:
        raise Refused("unavailable", "the guest needs python-gobject and at-spi2-core: %s" % error)
    import warnings
    warnings.simplefilter("ignore")
    if Atspi.init() not in (0, 1):
        raise Refused("unavailable", "no accessibility bus in the guest's desktop session")
    Atspi.set_timeout(800, 3000)


def quiet(call, *args, default=None):
    """One native read. An app may close a window, or the app itself, between two reads."""
    try:
        return call(*args)
    except (GLib.Error, RuntimeError, TypeError):
        return default


# --- the session -----------------------------------------------------------------------------------

def bus_status(value=None):
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    props = "org.freedesktop.DBus.Properties"
    if value is None:
        reply = bus.call_sync("org.a11y.Bus", "/org/a11y/bus", props, "Get",
                              GLib.Variant("(ss)", ("org.a11y.Status", "IsEnabled")), None, 0, 2000, None)
        return bool(reply.unpack()[0])
    bus.call_sync("org.a11y.Bus", "/org/a11y/bus", props, "Set",
                  GLib.Variant("(ssv)", ("org.a11y.Status", "IsEnabled", GLib.Variant("b", value))),
                  None, 0, 2000, None)
    return bus_status()


def hyprctl(what):
    """[] on another compositor: window titles, workspaces and screen points are extras."""
    try:
        return json.loads(subprocess.run(["hyprctl", what, "-j"], capture_output=True, timeout=3).stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return []


def windows():
    return [{"pid": w["pid"], "class": w["class"], "title": w["title"], "address": w["address"],
             "workspace": w["workspace"]["name"], "at": w["at"], "size": w["size"]} for w in hyprctl("clients")]


def applications():
    desktop = Atspi.get_desktop(0)
    found = []
    for index in range(quiet(desktop.get_child_count, default=0)):
        app = quiet(desktop.get_child_at_index, index)
        if app is None:
            continue
        found.append({"object": app, "name": quiet(app.get_name, default="") or "",
                      "pid": quiet(app.get_process_id, default=0), "bus": app.app.bus_name,
                      "toolkit": " ".join(filter(None, (quiet(app.get_toolkit_name), quiet(app.get_toolkit_version)))),
                      "children": quiet(app.get_child_count, default=0)})
    return found


def find_application(wanted):
    """The one app meant by a pid, or by part of its name, window class or window title."""
    open_windows = windows()
    rows = [row for row in applications() if row["children"] > 0]
    needle = str(wanted).lower()

    def names(row):
        mine = [w for w in open_windows if w["pid"] == row["pid"]]
        return [row["name"]] + [w["class"] for w in mine] + [w["title"] for w in mine]

    if needle.isdigit():
        hits = [row for row in rows if row["pid"] == int(needle)]
    else:
        hits = [row for row in rows if needle in [n.lower() for n in names(row)]] or \
               [row for row in rows if any(needle in n.lower() for n in names(row))]
    if len(hits) == 1:
        return hits[0]
    if hits:
        listed = ", ".join("%s (pid %d)" % (row["name"], row["pid"]) for row in hits)
        raise Refused("usage", "%r matches %d apps: %s; use the pid" % (wanted, len(hits), listed))
    shown = [w for w in open_windows if needle in (w["class"] + " " + w["title"]).lower() or needle == str(w["pid"])]
    raise Refused("unavailable", missing_message(wanted, shown))


def missing_message(wanted, shown):
    if not shown:
        return "no app matches %r; run `wrangle atspi apps`" % (wanted,)
    if not bus_status():
        return ("%s is open but exposes nothing: accessibility is off in the guest; run "
                "`wrangle atspi enable`" % shown[0]["class"])
    if "libreoffice" in shown[0]["class"].lower() or "soffice" in shown[0]["class"].lower():
        return ("%s is open but does not answer now, as LibreOffice does while a chart is being made or "
                "edited; use the screen (`wrangle vnc`) until that is closed" % shown[0]["class"])
    return ("%s is open but exposes nothing; a Chromium or Electron app must be started with "
            "--force-renderer-accessibility" % shown[0]["class"])


# --- reading ---------------------------------------------------------------------------------------

def state_names(states):
    kinds = Atspi.StateType
    named = (("checked", kinds.CHECKED), ("pressed", kinds.PRESSED), ("selected", kinds.SELECTED),
             ("expanded", kinds.EXPANDED), ("focused", kinds.FOCUSED), ("mixed", kinds.INDETERMINATE))
    found = [name for name, kind in named if states.contains(kind)]
    if not (states.contains(kinds.SENSITIVE) or states.contains(kinds.ENABLED)):
        found.append("disabled")
    return found


ACTIONS = {} # an element keeps its actions, and asking for them again is most of what a second read costs


def press_action(node):
    """[index, name] of the action a click would perform, or None. A busy app answers nothing, so that is
    asked again next time; an app that answered it has none is not. The name is read again on later reads, as
    "check" turns into "uncheck"."""
    key = (node.app.bus_name, node.path)
    if key not in ACTIONS:
        answered, found = find_press_action(node)
        if answered:
            ACTIONS[key] = found and found[0]
        return found
    index = ACTIONS[key]
    if index is None:
        return None
    return [index, quiet(Atspi.Action.get_action_name, node, index) or ""]


def find_press_action(node):
    """(answered, [index, name] or None): answered is False when the app did not say how many actions."""
    if quiet(node.get_action_iface) is None:
        return False, None
    count = quiet(node.get_n_actions)
    if count is None:
        return False, None
    names = [(quiet(Atspi.Action.get_action_name, node, i) or "") for i in range(min(count, 40))]
    lowered = [name.lower() for name in names]
    for wanted in PRESSES:
        if wanted in lowered:
            return True, [lowered.index(wanted), names[lowered.index(wanted)]]
    return True, None


def clip(text, limit):
    """Cut at a space, so half a key cannot slip past the host's secret detection."""
    if len(text) <= limit:
        return text
    head, space, _ = text[:limit].rpartition(" ")
    return (head if space else text[:limit]) + "…"


def name_digest(name):
    return hashlib.sha256(name.encode("utf-8", "replace")).hexdigest()[:16]


def text_of(node, limit=None):
    if quiet(node.get_text_iface) is None:
        return None
    count = quiet(Atspi.Text.get_character_count, node, default=0)
    text = quiet(Atspi.Text.get_text, node, 0, count if limit is None else min(count, limit + 1), default="")
    text = (text or "").replace("\ufffc", "")
    return text if limit is None else clip(text, limit)


def box_of(node):
    if quiet(node.get_component_iface) is None:
        return None
    rect = quiet(Atspi.Component.get_extents, node, Atspi.CoordType.WINDOW)
    return [rect.x, rect.y, rect.width, rect.height] if rect and rect.width > 0 and rect.height > 0 else None


def describe(node, depth, parent, everything):
    states = quiet(node.get_state_set)
    if states is None:
        return None
    # A window on a hidden workspace still counts as showing; a closed menu or tab does not. Most of an
    # app is closed menus, so nothing more is asked about them unless the caller wants them.
    showing = states.contains(Atspi.StateType.SHOWING)
    if not showing and depth > 0 and not everything:
        return None
    role = quiet(node.get_role_name, default="") or ""
    named = state_names(states)
    name = quiet(node.get_name, default="") or ""
    record = {"path": node.path, "role": role, "name": clip(name, NAME_CHARS), "name_sha": name_digest(name),
              "states": named, "depth": depth, "parent": parent, "ops": [], "box": box_of(node),
              "showing": showing}
    if role in PROTECTED:
        record["protected"] = True
        return record
    text = text_of(node, TEXT_CHARS)
    if text and states.contains(Atspi.StateType.EDITABLE) and set(text) <= MASK:
        record["protected"] = True
        return record
    if text and text != record["name"]:
        record["text"] = text
    editable = states.contains(Atspi.StateType.EDITABLE)
    record["editable"] = editable
    # A closed menu's items run without opening it. Anything else that is hidden is out of reach for a
    # person too; scrolled out of view is not hidden (visible, though not showing).
    hidden = not (showing or states.contains(Atspi.StateType.VISIBLE) or role in MENUS)
    if hidden:
        record["states"].append("hidden")
    if hidden or "disabled" in named:
        return record
    if editable and quiet(node.get_editable_text_iface) is not None:
        record["ops"].append("set-text")
    action = None if editable and role != "combo box" else press_action(node)
    if action:
        record["ops"].append("press")
        record["action"] = action
        if not name: # an icon button often has only a tooltip
            record["hint"] = clip(quiet(node.get_description, default="") or "", NAME_CHARS)
    return record


class Reader:
    """One bounded, depth-first read of an app's tree."""

    def __init__(self, everything=False):
        self.everything = everything
        self.records = []
        self.objects = {}
        self.limits = []
        self.count = 0
        self.deadline = time.monotonic() + READ_SECONDS

    def read(self, app):
        for index, node in self.children(app, "the app"):
            self.visit(node, 0, None, [index])
        for record in self.records:
            record["look"] = name_digest(repr(fingerprint(record)))
        return self

    def spent(self):
        return self.count >= MAX_NODES or time.monotonic() > self.deadline

    def children(self, node, label):
        count = quiet(node.get_child_count, default=0)
        if count > MAX_CHILDREN:
            self.limits.append("%s: read %d of %d children" % (label, MAX_CHILDREN, count))
        for index in range(min(count, MAX_CHILDREN)):
            if self.spent():
                note = "stopped after %d elements; the rest of the app was not read" % self.count
                if note not in self.limits:
                    self.limits.append(note)
                return
            child = quiet(node.get_child_at_index, index)
            if child is not None:
                yield index, child

    def visit(self, node, depth, parent, place):
        self.count += 1
        record = describe(node, depth, parent, self.everything)
        if record is None or record["path"] in self.objects:
            return
        record["place"] = place
        self.records.append(record)
        self.objects[record["path"]] = node
        label = "%s %r" % (record["role"], record["name"])
        if depth >= MAX_DEPTH:
            self.limits.append("%s: too deep, its children were not read" % label)
        elif record["role"] in TABLES and quiet(node.get_child_count, default=0) > MAX_CELLS:
            self.visit_cells(node, depth, label, record["path"])
        else:
            for index, child in self.children(node, label):
                self.visit(child, depth + 1, record["path"], place + [index])

    def visit_cells(self, table, depth, label, path):
        """Only the cells on screen, from the top left one. Off-screen rows can number a million."""
        row, first = self.top_left(table)
        read = 0
        while read < MAX_CELLS and not self.spent():
            column = first
            while read < MAX_CELLS and not self.spent():
                cell = quiet(Atspi.Table.get_accessible_at, table, row, column)
                states = cell and quiet(cell.get_state_set)
                if not states or not states.contains(Atspi.StateType.SHOWING):
                    break
                self.visit(cell, depth + 1, path, None)
                read += 1
                column += 1
            if column == first:
                break
            row += 1
        self.limits.append("%s: read %d visible cells; scroll for the rest" % (label, read))

    def top_left(self, table):
        rect = quiet(Atspi.Component.get_extents, table, Atspi.CoordType.WINDOW)
        if rect:
            cell = quiet(Atspi.Component.get_accessible_at_point, table, rect.x + 4, rect.y + 4,
                         Atspi.CoordType.WINDOW)
            place = cell and quiet(cell.get_table_cell) and quiet(Atspi.TableCell.get_position, cell)
            if place and place[0]:
                return place[1], place[2]
        return 0, 0


DOCUMENTS = {}


def fresh_read(row, everything=False):
    """Clears libatspi's cache first: it is only kept current by a main loop, which this has not got."""
    app = row["object"]
    app.clear_cache()
    if not row["toolkit"].startswith("Chromium"):
        return Reader(everything).read(app)
    if row["pid"] not in DOCUMENTS:
        remember_documents(row["pid"], Reader().read(app))
    for document, box in DOCUMENTS[row["pid"]]:
        quiet(Atspi.Component.get_accessible_at_point, document, box[0] + box[2] // 2, box[1] + box[3] // 2,
              Atspi.CoordType.WINDOW)
    time.sleep(0.12)
    reader = Reader(everything).read(app)
    remember_documents(row["pid"], reader)
    return reader


def remember_documents(pid, reader):
    DOCUMENTS[pid] = [(reader.objects[r["path"]], r["box"]) for r in reader.records
                      if r["role"].startswith("document") and r["box"]]


# --- acting ----------------------------------------------------------------------------------------

def fingerprint(record):
    # Focus moves on nearly every action, so it is reported but never taken as proof.
    return (record["role"], record["name"], record.get("text"),
            tuple(s for s in record["states"] if s != "focused"))


def restless(first, second, looks):
    """Elements that change by themselves (a clock, a progress bar), judged before anything is pressed:
    they differ between two reads now, or from the caller's last look. A recreated element that is the
    same as before is not restless either."""
    found = {change["path"] for change in tree_changes(first, second)}
    # Text the caller typed since then is not restless, so the host leaves editable fields out of `looks`.
    return found | {r["path"] for r in second if looks.get(r["path"], r["look"]) != r["look"]}


def shown_value(record):
    parts = [record["name"], record.get("text")] + [s for s in record["states"] if s != "focused"]
    return " ".join(repr(p) if i < 2 else "[%s]" % p for i, p in enumerate(parts) if p) or "(empty)"


def place_key(record, by_path):
    """Where an element sits, independent of its path. Calc gives a recreated cell a new path but the
    same box and parent; a cell whose parent was recreated too still has the same parent identity."""
    parent = by_path.get(record.get("parent"))
    parent_key = (parent["role"], parent["name"], parent.get("text"),
                  tuple(parent["box"]) if parent.get("box") else None) if parent else record.get("parent")
    place = record.get("place")
    box = record.get("box")
    return (tuple(place) if place is not None else None,
            tuple(box) if box else None, parent_key)


def recreated_pairs(old, new):
    """Gone and new records with the same fingerprint and place, as multisets: the same element given a
    new path is not a change. Pairing identical-looking elements cannot turn a real edit into no change:
    a new value, state, place or parent still differs."""
    gone = [r for path, r in old.items() if path not in new]
    fresh = [r for path, r in new.items() if path not in old]
    waiting = {}
    for record in fresh:
        key = (fingerprint(record), place_key(record, new))
        waiting.setdefault(key, []).append(record["path"])
    old_paired, new_paired = set(), set()
    for record in gone:
        key = (fingerprint(record), place_key(record, old))
        if waiting.get(key):
            old_paired.add(record["path"])
            new_paired.add(waiting[key].pop(0))
    return old_paired, new_paired


def tree_changes(before, after):
    old = {r["path"]: r for r in before}
    new = {r["path"]: r for r in after}
    gone_paired, new_paired = recreated_pairs(old, new)

    def change(kind, record, **values):
        return dict(values, kind=kind, path=record["path"], parent=record["parent"], role=record["role"])

    changes = []
    for path, record in new.items():
        if path not in old:
            if path not in new_paired:
                changes.append(change("new", record, to=shown_value(record)))
        elif fingerprint(old[path]) != fingerprint(record):
            changes.append(change("changed", record, **{"from": shown_value(old[path]), "to": shown_value(record)}))
    return changes + [change("gone", record, **{"from": shown_value(record)})
                      for path, record in old.items() if path not in new and path not in gone_paired]


def window_changes(before, after):
    old = {w["address"]: w for w in before}
    new = {w["address"]: w for w in after}
    return [{"kind": "window opened", "role": "window", "to": "%s %r" % (w["class"], w["title"])}
            for address, w in new.items() if address not in old] + \
           [{"kind": "window closed", "role": "window", "from": "%s %r" % (w["class"], w["title"])}
            for address, w in old.items() if address not in new]


def locate(row, target):
    """The very element that was observed. A different or renamed one is stale, never a near match."""
    node = at_place(row, target)
    if node is None:
        node = fresh_read(row, everything=True).objects.get(target["path"])
    record = node and describe(node, 1, None, True)
    if not record:
        raise Refused("stale", "that element is gone; observe again")
    if (record["role"], record["name_sha"]) != (target["role"], target["name_sha"]):
        raise Refused("stale", "that element is now %s %r; observe again" % (record["role"], record["name"]))
    return node, record


def at_place(row, target):
    """The shortcut to an element that has not moved. Its identity decides, never its position."""
    node = row["object"]
    node.clear_cache()
    for index in target.get("place") or []:
        node = node and quiet(node.get_child_at_index, index)
    return node if target.get("place") and node and node.path == target["path"] else None


def acting_app(request):
    for row in applications():
        if row["pid"] == request["pid"] and row["bus"] == request["bus"]:
            return row
    raise Refused("stale", "the app was closed or restarted; observe again")


def action_names(node):
    if quiet(node.get_action_iface) is None:
        return []
    return [(quiet(Atspi.Action.get_action_name, node, i) or "")
            for i in range(min(quiet(node.get_n_actions, default=0), 40))]


def combo_owner_path(node, record):
    """The combo box above a menu/list item, or None for a popup in its own window."""
    if record["role"] == "combo box":
        return None
    parent = quiet(node.get_parent)
    for _ in range(20):
        if parent is None:
            return None
        if (quiet(parent.get_role_name, default="") or "") == "combo box":
            return parent.path
        parent = quiet(parent.get_parent)
    return None


OPEN = ("expanded", "checked", "pressed")
ELSEWHERE = ("menu", "menu bar", "tool bar", "document") # what an item in a combo box's popup is never under


def is_open(record):
    return any(s in record["states"] for s in OPEN)


def in_a_popup(node):
    """Whether an item can be in a combo box's popup. A menu's item or a sheet's cell cannot, whatever
    has the focus."""
    above = quiet(node.get_parent)
    for _ in range(40):
        if above is None:
            break
        if (quiet(above.get_role_name, default="") or "").startswith(ELSEWHERE):
            return False
        above = quiet(above.get_parent)
    return True


def open_combo_path(records):
    """The combo box whose popup a detached item belongs to: open combos are expanded, checked or
    pressed, or at least focused (Qt's popup is a separate dialog)."""
    combos = [r for r in records if r["role"] == "combo box"]
    for states in (OPEN, ("focused",)):
        active = [r["path"] for r in combos if any(s in r["states"] for s in states)]
        if len(active) == 1:
            return active[0]
    return None


def combo_steps(names, fallback):
    """How to pick an item: LibreOffice's popup cells need edit (select and focus) then activate (commit);
    the other toolkits' one press/select/click action is enough."""
    lowered = [name.lower() for name in names]
    if "edit" in lowered and "activate" in lowered:
        return ["edit", "activate"]
    return [fallback]


ITEM_ROLES = ("menu item", "check menu item", "radio menu item", "list item", "table cell", "option", "tree item")
VALUE_ROLES = ("text", "label", "entry", "static", "paragraph")


def combo_value_reading(records, combo_path, item_name, target_path, selected_name=None):
    """What proves the combo box itself now reads as the chosen item, or False."""
    by_path = {r["path"]: r for r in records}
    combo = by_path.get(combo_path)
    if combo is None:
        return False
    if combo["name"] == item_name or combo.get("text") == item_name:
        return "the combo box reads %r" % item_name
    for record in records:
        if record["path"] == combo_path or record["role"] not in VALUE_ROLES:
            continue
        if record["name"] != item_name and record.get("text") != item_name:
            continue
        parent = by_path.get(record["parent"])
        inside = False
        for _ in range(20):
            if parent is None:
                break
            if parent["path"] == combo_path:
                inside = True
                break
            if parent["role"] in ("menu", "list", "list box", "table", "scroll pane", "tree"):
                break
            parent = by_path.get(parent["parent"])
        if inside:
            return "the combo box reads %r" % item_name
    if selected_name == item_name:
        return "the combo box has %r selected" % item_name
    target = by_path.get(target_path) # in an open popup, selected is only highlighted
    if target and "selected" in target["states"] and not is_open(combo):
        return "%r is selected in the combo box" % item_name
    return False


def selected_child_name(node):
    if node is None or quiet(node.get_selection_iface) is None:
        return None
    count = quiet(Atspi.Selection.get_n_selected_children, node, default=0)
    if not count:
        return None
    child = quiet(Atspi.Selection.get_selected_child, node, 0)
    return child and (quiet(child.get_name, default="") or "")


def combo_reads(reader, combo_path, item_name, target_path):
    node = reader.objects.get(combo_path)
    return combo_value_reading(reader.records, combo_path, item_name, target_path,
                               selected_child_name(node))


def selected_in_popup(closed, opened, item_name):
    added = {change["path"] for change in tree_changes(closed, opened) if change["kind"] == "new"}
    return any(r["path"] in added and r["role"] in ITEM_ROLES and r["name"] == item_name
               and "selected" in r["states"] for r in opened)


def reopen_combo_check(row, combo_path, item_name):
    """LibreOffice exposes no value on the combo box and drops the popup item when it commits. Reopen
    the combo, read the item's selected state, then close it again. Only what opening it added counts:
    the app may show the same name elsewhere, selected."""
    reader = fresh_read(row, everything=True)
    combo = next((r for r in reader.records if r["path"] == combo_path), None)
    node = reader.objects.get(combo_path)
    if not combo or node is None or "press" not in combo["ops"] or not combo.get("action"):
        return False
    if is_open(combo) or not quiet(Atspi.Action.do_action, node, combo["action"][0], default=False):
        return False # still open: the app did not take the choice
    time.sleep(0.15)
    closed, reader = reader.records, fresh_read(row, everything=True)
    selected = selected_in_popup(closed, reader.records, item_name)
    combo = next((r for r in reader.records if r["path"] == combo_path), None)
    node = reader.objects.get(combo_path)
    if combo and node and is_open(combo) and combo.get("action"):
        quiet(Atspi.Action.do_action, node, combo["action"][0], default=False)
        time.sleep(0.1)
    return "the combo box has %r selected" % item_name if selected else False


def press_combo_item(row, node, record, combo_path, before, windows_before):
    item_name = record["name"] or record.get("text") or ""
    names = action_names(node)
    lowered = [name.lower() for name in names]
    steps = combo_steps(names, record["action"][1])
    for step in steps:
        if step.lower() not in lowered or not quiet(Atspi.Action.do_action, node, lowered.index(step.lower()),
                                                    default=False):
            raise Refused("unavailable", "the app refused %r on %s %r" % (step, record["role"], record["name"]))
        if len(steps) > 1:
            time.sleep(0.1)
    deadline = time.monotonic() + CONFIRM_SECONDS
    detail = False
    while time.monotonic() < deadline:
        time.sleep(0.08)
        reader = fresh_read(row, everything=True)
        detail = combo_reads(reader, combo_path, item_name, record["path"])
        if detail or record["path"] not in reader.objects: # its popup is gone, so nothing more will show
            break
    if not detail:
        detail = reopen_combo_check(row, combo_path, item_name)
    final = fresh_read(row)
    changes = tree_changes(before, final.records) + window_changes(windows_before, windows())
    if detail:
        return dict(snapshot(row, final), verdict="confirmed", detail=detail, changes=changes)
    return dict(snapshot(row, final), verdict="unconfirmed",
                detail="the combo box does not read back as %r" % item_name, changes=changes)


def check_pressable(record):
    if "press" not in record["ops"]:
        reason = next(("is " + s for s in ("hidden", "disabled") if s in record["states"]), "has no press action")
        raise Refused("stale", "%s %r %s" % (record["role"], record["name"], reason))


def run_press(row, node, record, before, moving, windows_before):
    combo_path = combo_owner_path(node, record) if record["role"] in ITEM_ROLES else None
    if combo_path is None and record["role"] in ITEM_ROLES and in_a_popup(node):
        combo_path = open_combo_path(before)
    if combo_path:
        return press_combo_item(row, node, record, combo_path, before, windows_before)
    watch = Watch(row, record, before, windows_before, moving)
    if not quiet(Atspi.Action.do_action, node, record["action"][0], default=False):
        raise Refused("unavailable", "the app refused %r on %s %r" % (record["action"][1], record["role"], record["name"]))
    verdict, detail = watch.judge(node)
    moving |= watch.restless # a batch judges its later steps, and its summary, with what this one learned
    return dict(snapshot(row, watch.reader), verdict=verdict, detail=detail, changes=watch.changes)


def press(request):
    row = acting_app(request)
    node, record = locate(row, request["target"])
    check_pressable(record)
    windows_before = windows()
    before, moving = baseline(row, request.get("looks", {}))
    return run_press(row, node, record, before, moving, windows_before)


def baseline(row, looks):
    """The app before a press, and what moves in it by itself. The caller's last look settles that at no
    cost; a second read is needed only for what appeared since."""
    first = before = fresh_read(row).records
    if any(r["path"] not in looks and not r.get("editable") for r in first):
        time.sleep(0.15)
        before = fresh_read(row).records
    return before, restless(first, before, looks)


class Watch:
    """Reads an app after a press until something proves the press worked, or time runs out."""

    def __init__(self, row, target, before, windows_before, restless_paths):
        self.row = row
        self.target = target
        self.before = before
        self.windows_before = windows_before
        self.restless = set(restless_paths) - {target["path"]}
        self.seen = {}
        self.reader = None
        self.changes = []

    def read(self):
        self.reader = fresh_read(self.row)
        self.changes = tree_changes(self.before, self.reader.records) + window_changes(self.windows_before, windows())
        for change in self.changes:
            values = self.seen.setdefault(change.get("path"), [])
            if change.get("path") != self.target["path"] and change.get("to") not in values[-1:]:
                values.append(change.get("to"))
                if change["kind"] == "changed" and len(values) >= RESTLESS_READS:
                    self.restless.add(change["path"])
        for change in self.changes: # a page replaces a clock's text node each tick; its parent stays
            change["restless"] = change.get("path") in self.restless or change.get("parent") in self.restless
        self.changes.sort(key=lambda change: change["restless"])

    def flipped(self):
        """A control that flips proves itself: None for any other control, else what it did."""
        now = next((r for r in self.reader.records if r["path"] == self.target["path"]), None)
        if self.target["role"] not in FLIPS or now is None:
            return None
        was, is_now = ([s for s in ON if s in record["states"]] for record in (self.target, now))
        return was != is_now and "%s: %s -> %s" % ((was + is_now)[0], "yes" if was else "no", "yes" if is_now else "no")

    def other_menu(self):
        """The menu that opened in place of the pressed one: LibreOffice opens File, whichever is pressed."""
        if self.target["role"] != "menu":
            return None
        old = {r["path"] for r in self.before if "selected" in r["states"]}
        opened = [r for r in self.reader.records if r["role"] == "menu" and "selected" in r["states"]
                  and r["path"] not in old and r["parent"] == self.target["parent"]]
        return next((r["name"] for r in opened if self.target["path"] not in [o["path"] for o in opened]), None)

    def proof(self):
        flip = self.flipped()
        if flip is not None:
            return flip
        return "the app changed" if any(not change["restless"] for change in self.changes) else False

    def wait_for_flip(self, node, deadline):
        """A check box is asked by itself until it flips, which spares reading the whole app to find out."""
        was = [s for s in ON if s in self.target["states"]]
        while time.monotonic() < deadline:
            time.sleep(0.04)
            node.clear_cache()
            states = quiet(node.get_state_set)
            if states is None or [s for s in state_names(states) if s in ON] != was:
                return

    def judge(self, node=None):
        deadline = time.monotonic() + CONFIRM_SECONDS
        proof = False
        if node is not None and self.target["role"] in FLIPS:
            self.wait_for_flip(node, deadline - 0.5)
            time.sleep(0.12)
            self.read()
            proof = self.flipped()
            if proof:
                return "confirmed", proof
        while not proof and time.monotonic() < deadline:
            time.sleep(0.08)
            self.read()
            proof = self.proof()
        if proof: # let a dialog or a page finish appearing
            time.sleep(0.2)
            self.read()
            wrong = self.other_menu()
            if wrong:
                return "unconfirmed", "the app opened the %r menu instead" % wrong
            return "confirmed", self.proof() or proof
        if self.flipped() is False:
            return "unconfirmed", "the app accepted the press, but this %s did not flip" % self.target["role"]
        if self.changes:
            return "unconfirmed", "the app accepted the press, but only things that change by themselves changed"
        return "unconfirmed", "the app accepted the press, but nothing in it changed within %g s" % CONFIRM_SECONDS


def check_settable(record):
    if "set-text" not in record["ops"]:
        raise Refused("stale", "%s %r does not take text through AT-SPI" % (record["role"], record["name"]))


MILLIMETRES = {"mm": 1.0, "cm": 10.0, "in": 25.4, "pt": 25.4 / 72, "pc": 25.4 / 6}
RESTS = ("text", "entry", "spin button", "check box", "button", "push button", "combo box") # focus alone does nothing


def measure(text):
    """[number, unit, half of its last digit] of what a number box shows, or None."""
    found = re.fullmatch(r"\s*([-+]?\d+(?:[.,](\d+))?)\s*([^\d\s]*)\s*", text or "")
    if not found:
        return None
    unit = found.group(3).lower()
    unit = "in" if unit in ('"', "\u2033", "\u201d", "inch", "inches") else unit
    return float(found.group(1).replace(",", ".")), unit, 0.5 * 10 ** -len(found.group(2) or "")


def same_amount(wanted, shown):
    """A number box rewrites what it takes: 20 mm becomes 0.79 inches. A limit it applied is not the same."""
    asked, got = measure(wanted), measure(shown)
    if not asked or not got:
        return False
    unit = asked[1] or got[1]
    if unit == got[1]:
        return abs(asked[0] - got[0]) <= got[2] * 1.01
    if unit not in MILLIMETRES or got[1] not in MILLIMETRES:
        return False
    return abs(asked[0] * MILLIMETRES[unit] / MILLIMETRES[got[1]] - got[0]) <= got[2] * 1.01


def same_colour(wanted, shown):
    """#ff0000 and #FF0000. Letter case may matter in any other text."""
    return bool(re.fullmatch(r"#?[0-9a-fA-F]{6}", wanted)) and wanted.lstrip("#").lower() == (shown or "").lstrip("#").lower()


def applies_on_leaving(record, by_path):
    """Number boxes, and one-line fields in a dialog. Elsewhere leaving a field may undo or send it."""
    if record["role"] == "spin button":
        return True
    above = by_path.get(record["path"], record)
    while above and above["role"] != "dialog":
        above = by_path.get(above.get("parent"))
    return bool(above) and record["role"] in ("text", "entry")


def resting_place(record, reader):
    """The nearest other control in the same window that can hold the focus."""
    by_path = {r["path"]: r for r in reader.records}

    def window(one):
        while one and by_path.get(one.get("parent")) and one["role"] not in ("dialog", "frame", "window"):
            one = by_path[one["parent"]]
        return one and one["path"]

    paths = [r["path"] for r in reader.records]
    if record["path"] not in paths:
        return None
    here, mine = paths.index(record["path"]), window(by_path[record["path"]])
    for _, other in sorted(enumerate(reader.records), key=lambda pair: abs(pair[0] - here)):
        if other["path"] == record["path"] or other["role"] not in RESTS or not other.get("showing") or \
                "disabled" in other["states"] or window(other) != mine:
            continue
        node = reader.objects.get(other["path"])
        states = node and quiet(node.get_state_set)
        if states and states.contains(Atspi.StateType.FOCUSABLE):
            return node
    return None


def leave_and_return(node, rest):
    """True when the focus went away and came back, which makes the app take what the field shows."""
    left = quiet(Atspi.Component.grab_focus, rest, default=False)
    time.sleep(0.2)
    back = quiet(Atspi.Component.grab_focus, node, default=False)
    return bool(left and back)


def run_set_text(row, node, record, wanted, before):
    reader = fresh_read(row)
    rest = None
    if applies_on_leaving(record, {r["path"]: r for r in reader.records}):
        rest = resting_place(record, reader)
        if rest is not None:
            quiet(Atspi.Component.grab_focus, node)
            time.sleep(0.1)
    if not quiet(Atspi.EditableText.set_text_contents, node, wanted, default=False):
        raise Refused("unavailable", "the app refused text for %s %r" % (record["role"], record["name"]))
    reads, deadline = None, time.monotonic() + CONFIRM_SECONDS
    while reads != wanted and time.monotonic() < deadline:
        time.sleep(0.1)
        reads = text_of(node)
    left = rest is not None and leave_and_return(node, rest)
    time.sleep(0.15) # a field may validate, format or clear itself just after
    reads = text_of(node)
    reader = fresh_read(row)
    changes = [c for c in tree_changes(before, reader.records) if c["path"] != record["path"]]
    if reads == wanted:
        verdict = "confirmed"
        detail = "the field reads back exactly" + (
            ", also after the focus left it" if left else
            " (a dialog may take it only after Return or Tab in the field)")
    elif left and (same_colour(wanted, reads) or record["role"] == "spin button" and same_amount(wanted, reads)):
        verdict, detail = "confirmed", "the field took it and shows %r" % clip(reads, TEXT_CHARS)
    else:
        shown = "nothing" if reads is None else repr(clip(reads, TEXT_CHARS))
        verdict, detail = "unconfirmed", "the field reads %s instead" % shown
    return dict(snapshot(row, reader), verdict=verdict, detail=detail, changes=changes)


def set_text(request):
    wanted = request["text"]
    if len(wanted) > MAX_SET_TEXT:
        raise Refused("usage", "text is longer than %d characters" % MAX_SET_TEXT)
    row = acting_app(request)
    node, record = locate(row, request["target"])
    check_settable(record)
    before = fresh_read(row).records
    return run_set_text(row, node, record, wanted, before)


# --- steps -----------------------------------------------------------------------------------------

def normalize_name(value):
    text = " ".join((value or "").split()).casefold()
    for suffix in ("...", "\u2026"):
        if text.endswith(suffix):
            return text[:-len(suffix)].rstrip()
    return text


def menu_title(record, by_path):
    """A closed menu item's path as observe lists it: "Data > Sort > Descending"."""
    names = [record.get("name", "")]
    parent = by_path.get(record.get("parent"))
    role = record.get("role", "")
    while "menu" in role and parent and "menu" in parent.get("role", ""):
        if parent.get("role") == "menu":
            names.insert(0, parent.get("name", ""))
        parent = by_path.get(parent.get("parent"))
    return " > ".join(name for name in names if name)


def named_matches(records, name, action):
    wanted = normalize_name(name)
    needed = "set-text" if action in ("set_text", "set-text") else "press"
    by_path = {record["path"]: record for record in records}
    matches = []
    for record in records:
        if needed not in record.get("ops", []):
            continue
        if any(state in record.get("states", []) for state in ("hidden", "disabled")):
            continue
        if normalize_name(record.get("name", "")) == wanted or \
                normalize_name(menu_title(record, by_path)) == wanted:
            matches.append(record)
    return matches


def choose_named(records, name, action, earlier=()):
    """Pick one element for a name step; never guess between matches. Pure. Gives the element or None,
    whether it is new since `earlier`, and every match that was in the running."""
    matches = named_matches(records, name, action)
    arrived = new_matches(matches, records, name, action, earlier)
    pool = arrived or matches
    if len(pool) > 1: # what just appeared goes first, then "Sort..." asked for as "Sort..." beats "Sort"
        pool = exact_matches(pool, records, name) or pool
    return (pool[0] if len(pool) == 1 else None), bool(arrived), pool


def closed_item(record):
    return record.get("showing") is False and record.get("role") in MENUS


def new_matches(matches, records, name, action, earlier):
    """The matches that could not be used before: they were not there, were in a closed menu, were
    disabled, or had another name. An element recreated in its old place is not new."""
    usable = {r["path"] for r in named_matches(list(earlier), name, action) if not closed_item(r)}
    _gone, recreated = recreated_pairs({r["path"]: r for r in earlier}, {r["path"]: r for r in records})
    return [r for r in matches if not closed_item(r) and r["path"] not in usable and r["path"] not in recreated]


def exact_matches(matches, records, name):
    wanted, by_path = " ".join(name.split()), {r["path"]: r for r in records}
    return [r for r in matches if wanted in (" ".join(r.get("name", "").split()), menu_title(r, by_path))]


def match_label(record, by_path):
    parent = by_path.get(record.get("parent"))
    where = " under %s %r" % (parent.get("role"), parent.get("name")) if parent else ""
    return "%s %r%s" % (record.get("role"), record.get("name"), where)


def named_refusal(name, matches, records):
    by_path = {item["path"]: item for item in records}
    listed = "; ".join(match_label(item, by_path) for item in matches)
    return Refused("stale", "%r matches %d elements: %s; use a ref or a more exact name" %
                   (name, len(matches), listed))


def find_named(row, name, action, earlier, settling):
    """The one element with this name. After a press that may still be opening something (`settling`),
    a match that was there all along is taken only once nothing new has turned up for a moment."""
    started, closed = time.monotonic(), None
    settling = settling and " > " not in name # a menu path can only mean that item
    while True:
        reader = fresh_read(row)
        record, new, matches = choose_named(reader.records, name, action, earlier)
        late = time.monotonic() - started >= (NAME_SECONDS if not (matches or closed) else STALE_SECONDS)
        if not matches and (closed is None or late): # closed menus are slow to read, so not each time
            full = fresh_read(row, everything=True)
            found = choose_named(full.records, name, action, earlier)
            closed = (full,) + found if found[2] else closed
        if not matches and closed:
            reader, record, new, matches = closed
        if matches and (new and record or not settling or late):
            if record is None:
                raise named_refusal(name, matches, reader.records)
            return reader.objects[record["path"]], record
        if not matches and late:
            raise Refused("stale", "no element named %r takes %s within %g s; observe again" %
                          (name, "press" if action == "press" else "text", NAME_SECONDS))
        time.sleep(0.15)


def validate_steps(items):
    if not isinstance(items, list) or not (1 <= len(items) <= MAX_BATCH):
        raise Refused("usage", "steps takes 1 to %d steps" % MAX_BATCH)
    for index, step in enumerate(items, 1):
        if not isinstance(step, dict):
            raise Refused("usage", "step %d: must be an object" % index)
        action = step.get("action")
        if action not in ("press", "set_text"):
            raise Refused("usage", "step %d: unknown action %r" % (index, action))
        has_ref, has_name = "ref" in step, "name" in step
        if has_ref == has_name:
            raise Refused("usage", "step %d: takes exactly one of ref or name" % index)
        if has_ref and "target" not in step:
            raise Refused("usage", "step %d: missing target" % index)
        if has_name and not isinstance(step.get("name"), str):
            raise Refused("usage", "step %d: name must be a string" % index)
        if action == "set_text":
            if not isinstance(step.get("text"), str):
                raise Refused("usage", "step %d: missing text" % index)
            if len(step["text"]) > MAX_SET_TEXT:
                raise Refused("usage", "step %d: text is longer than %d characters" % (index, MAX_SET_TEXT))
    return items


def step_label(step, record):
    if record is not None and record.get("name"):
        return record["name"]
    if step.get("name"):
        return step["name"]
    return "#%s" % step.get("ref", "?")


def step_once(row, step, state):
    """Run one step through the same checks and actions as a single command."""
    action = step["action"]
    if "name" in step:
        node, record = find_named(row, step["name"], action, state["before"], state["settling"])
    else:
        node, record = locate(row, step["target"])
    if action == "press":
        check_pressable(record)
        # Read now, not before the name was found: what turned up meanwhile must not count as proof.
        windows_before = windows()
        before, moving = baseline(row, state["looks"])
        reply = run_press(row, node, record, before, moving, windows_before)
        state["restless"] |= moving
    else:
        check_settable(record)
        before = fresh_read(row).records
        reply = run_set_text(row, node, record, step["text"], before)
    state["before"] = before
    # A flipped check box or a chosen combo box item is done; any other press may still open something.
    state["settling"] = action == "press" and record["role"] not in FLIPS and \
        "the combo box" not in reply["detail"]
    return step_label(step, record), reply


def steps(request):
    items = validate_steps(request.get("steps"))
    row = acting_app(request)
    windows_start = windows()
    looks = request.get("looks", {})
    start, moving = baseline(row, looks)
    state = {"before": start, "looks": looks, "restless": moving, "settling": False}
    results, completed = [], 0
    for index, step in enumerate(items):
        action, label = step["action"], step_label(step, None)
        try:
            label, reply = step_once(row, step, state)
        except Refused as error:
            results.append({"index": index, "action": action, "label": label, "status": "stopped",
                            "verdict": "refused", "kind": error.kind, "detail": str(error)})
            break
        verdict = reply["verdict"]
        results.append({"index": index, "action": action, "label": label,
                        "status": "confirmed" if verdict == "confirmed" else "stopped",
                        "verdict": verdict, "detail": reply["detail"]})
        if verdict != "confirmed":
            break
        completed += 1
        state["looks"] = {r["path"]: r["look"] for r in reply["nodes"] if not r.get("editable")}
    return steps_reply(row, results, completed, len(items), start, windows_start, state["restless"])


def steps_reply(row, results, completed, total, start, windows_start, restless_paths):
    reader = fresh_read(row)
    changes = tree_changes(start, reader.records) + window_changes(windows_start, windows())
    for change in changes:
        change["restless"] = change.get("path") in restless_paths or change.get("parent") in restless_paths
    changes.sort(key=lambda change: change["restless"])
    last = results[-1]
    reply = dict(snapshot(row, reader), steps=results, completed=completed, total=total, changes=changes)
    if completed == total:
        return dict(reply, verdict="confirmed", detail="%d of %d steps confirmed" % (completed, total))
    reply["detail"] = "step %d: %s" % (last["index"] + 1, last["detail"])
    if last["verdict"] == "refused":
        return dict(reply, verdict="refused", kind=last["kind"])
    return dict(reply, verdict="unconfirmed")


# --- replies ---------------------------------------------------------------------------------------

def place_on_screen(records, mine):
    """Where to click each element over VNC: its window's position from Hyprland plus its own place in
    the window. AT-SPI's screen coordinates are wrong on Wayland. Left out when it is not on screen, or
    when two of the app's windows have the same title."""
    active = {m["activeWorkspace"]["name"] for m in hyprctl("monitors") if "activeWorkspace" in m}
    origin = None
    for record in records:
        if record["depth"] == 0:
            matches = [w for w in mine if w["title"] == record["name"]] or (mine if len(mine) == 1 else [])
            window = matches[0] if len(matches) == 1 and matches[0]["workspace"] in active else None
            origin = window and window["at"]
        box = record["box"]
        if origin and box and record["showing"]:
            record["screen"] = [origin[0] + box[0] + box[2] // 2, origin[1] + box[1] + box[3] // 2]


def snapshot(row, reader):
    mine = [w for w in windows() if w["pid"] == row["pid"]]
    place_on_screen(reader.records, mine)
    roles = {r["role"] for r in reader.records}
    hint = None
    if row["toolkit"].startswith("Chromium") and not any(role.startswith("document") for role in roles):
        hint = "only the window frame is exposed: restart this app with --force-renderer-accessibility"
    return {"app": {k: row[k] for k in ("name", "pid", "bus", "toolkit")}, "windows": mine,
            "nodes": reader.records, "limits": reader.limits, "hint": hint}


def list_apps():
    open_windows = windows()
    rows = [{k: v for k, v in row.items() if k != "object"} for row in applications()]
    exposed = {row["pid"] for row in rows if row["children"] > 0}
    for row in rows:
        row["windows"] = [w for w in open_windows if w["pid"] == row["pid"]]
    return {"enabled": bus_status(), "apps": rows, "silent": [w for w in open_windows if w["pid"] not in exposed]}


def answer(request):
    op = request["op"]
    if op == "apps":
        return list_apps()
    if op == "enable":
        return {"enabled": bus_status(True)}
    if op == "observe":
        row = find_application(request["app"])
        return snapshot(row, fresh_read(row, request.get("all", False)))
    if op == "press":
        return press(request)
    if op == "set-text":
        return set_text(request)
    if op == "steps":
        return steps(request)
    raise Refused("usage", "unknown operation %r" % (op,))


def main(text):
    try:
        session_environment()
        load_atspi()
        reply = answer(json.loads(text))
    except Refused as refusal:
        reply = {"error": str(refusal), "kind": refusal.kind}
    except Exception as error: # one JSON line whatever happens, not a traceback in ssh's stderr
        reply = {"error": "%s: %s" % (type(error).__name__, error), "kind": "unavailable"}
    print(MARKER + json.dumps(reply), flush=True)
