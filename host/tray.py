#!/usr/bin/env python3
"""The t3-sandbox tray icon on Linux desktops, started at login through XDG
autostart (`t3-sandbox tray`). It shows whether the sandbox runs, whether
t3-sandbox has an update (host/status.sh) and whether doctor found a
problem, with a menu to act on them.

It speaks StatusNotifierItem and its menu protocol, com.canonical.dbusmenu,
over D-Bus itself through Gio, instead of using libappindicator. The only
dependency is then PyGObject, which desktops usually ship already and which
stays architecture-independent. AppIndicator would add GTK and a library
whose package name differs on every distro and between its Ayatana and
Canonical forks, for a flat menu that takes about 100 lines here. Desktops
without a StatusNotifierItem host, such as GNOME without the AppIndicator
extension, show nothing, so the tray exits there.

Usage: tray.py T3_SANDBOX   (the t3-sandbox command to run)
"""

import os
import shutil
import subprocess
import sys
import time

try:
    import gi

    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib
except (ImportError, ValueError, AttributeError):  # AttributeError: a bare gi folder
    print("t3-sandbox tray: needs PyGObject (python3-gi, python3-gobject or python-gobject)", file=sys.stderr)
    sys.exit(0)

T3_SANDBOX = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
# The icons' folder, sent as the item's IconThemePath: hosts that read the
# icon theme only when they start, such as quickshell, don't see icons
# installed after that. Where nfpm.yaml installs them, or in a checkout.
ICONS = next((d for d in (os.path.normpath(os.path.join(HERE, "../../icons/hicolor/scalable/apps")),
                          os.path.normpath(os.path.join(HERE, "../package/icons")))
              if os.path.isfile(os.path.join(d, "t3-sandbox.svg"))), "")
# _status is cheap: it reads a cached release check (host/status.sh).
STATUS_EVERY = 60
# doctor can take about 95 seconds of retries, so it runs rarely, in the
# background, and sooner after a failure, which may be a sandbox that was
# still starting.
DOCTOR_AFTER_START = 120
DOCTOR_EVERY = 6 * 3600
DOCTOR_RETRY = 1800
# The panel, which owns the watcher, may start after autostart apps.
WATCHER_WAIT = 120

# The user's default terminal first, then common ones, each with what goes
# before the command it runs.
TERMINALS = [
    ("xdg-terminal-exec", []),
    ("x-terminal-emulator", ["-e"]),  # Debian's alternatives
    ("konsole", ["-e"]),
    ("gnome-terminal", ["--"]),
    ("ptyxis", ["--"]),
    ("kgx", ["--"]),
    ("cosmic-term", ["-e"]),
    ("xfce4-terminal", ["-x"]),
    ("mate-terminal", ["-x"]),
    ("tilix", ["-e"]),
    ("ghostty", ["-e"]),
    ("alacritty", ["-e"]),
    ("kitty", []),
    ("foot", []),
    ("xterm", ["-e"]),
]

INTERFACES = """
<node>
  <interface name="org.kde.StatusNotifierItem">
    <property name="Category" type="s" access="read"/>
    <property name="Id" type="s" access="read"/>
    <property name="Title" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="IconName" type="s" access="read"/>
    <property name="IconThemePath" type="s" access="read"/>
    <property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
    <property name="ItemIsMenu" type="b" access="read"/>
    <property name="Menu" type="o" access="read"/>
    <method name="ContextMenu"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <method name="Activate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <method name="SecondaryActivate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <method name="Scroll"><arg type="i" direction="in"/><arg type="s" direction="in"/></method>
    <signal name="NewIcon"/>
    <signal name="NewToolTip"/>
  </interface>
  <interface name="com.canonical.dbusmenu">
    <property name="Version" type="u" access="read"/>
    <property name="TextDirection" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="IconThemePath" type="as" access="read"/>
    <method name="GetLayout">
      <arg type="i" direction="in"/><arg type="i" direction="in"/><arg type="as" direction="in"/>
      <arg type="u" direction="out"/><arg type="(ia{sv}av)" direction="out"/>
    </method>
    <method name="GetGroupProperties">
      <arg type="ai" direction="in"/><arg type="as" direction="in"/><arg type="a(ia{sv})" direction="out"/>
    </method>
    <method name="GetProperty">
      <arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/>
    </method>
    <method name="Event">
      <arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/><arg type="u" direction="in"/>
    </method>
    <method name="EventGroup"><arg type="a(isvu)" direction="in"/><arg type="ai" direction="out"/></method>
    <method name="AboutToShow"><arg type="i" direction="in"/><arg type="b" direction="out"/></method>
    <method name="AboutToShowGroup">
      <arg type="ai" direction="in"/><arg type="ai" direction="out"/><arg type="ai" direction="out"/>
    </method>
    <signal name="LayoutUpdated"><arg type="u"/><arg type="i"/></signal>
  </interface>
</node>
"""


class Tray:
    def __init__(self, bus):
        self.bus = bus
        self.status = {}
        self.doctor_ok = None  # None: not run since the sandbox last changed
        self.doctor_running = False
        self.doctor_stale = False  # the sandbox changed while doctor ran
        self.doctor_due = time.monotonic() + DOCTOR_AFTER_START
        self.seen = None  # the sandbox as the last poll found it
        self.revision = 1
        self.registered = False

    # What the icon and menu show.

    def lines(self):
        s = self.status
        state = s.get("state")
        if state is None:
            out = ["Checking the sandbox…"]
        elif state == "RUNNING":
            out = ["The sandbox is running"]
        elif state == "missing":
            out = ["No sandbox yet: run t3-sandbox up"]
        else:
            out = [f"The sandbox is {state.lower()}"]
        if s.get("update") == "release":
            out.append(f"t3-sandbox {s['latest']} is out")
        elif s.get("update") == "up":
            out.append(f"t3-sandbox {s['installed']} is installed but not applied")
        if self.doctor_ok is False:
            out.append("Doctor found a problem")
        return out

    def icon(self):
        if self.status.get("state") != "RUNNING":
            return "t3-sandbox-stopped"
        if self.doctor_ok is False:
            return "t3-sandbox-problem"
        if self.status.get("update"):
            return "t3-sandbox-update"
        return "t3-sandbox"

    def items(self):
        """(id, label, action) in menu order; a None label is a separator."""
        update = self.status.get("update")
        items = [(1, " · ".join(self.lines()), None), (2, "Open T3", self.open_t3)]
        if update:
            label = f"Update to {self.status['latest']}" if update == "release" else "Update (apply with t3-sandbox up)"
            items.append((3, label, self.update))
        items += [(4, "Doctor", self.doctor), (5, "Pair a device", self.pair), (6, None, None), (7, "Quit", self.quit)]
        return items

    def changed(self):
        self.revision += 1
        for path, iface, signal, args in [
            ("/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon", None),
            ("/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewToolTip", None),
            ("/MenuBar", "com.canonical.dbusmenu", "LayoutUpdated", GLib.Variant("(ui)", (self.revision, 0))),
        ]:
            self.bus.emit_signal(None, path, iface, signal, args)

    # Polling, all asynchronous so the menu never waits on a command.

    def poll(self):
        # Uninstalled: nothing left to watch.
        if not os.path.exists(T3_SANDBOX):
            loop.quit()
            return False

        def done(code, out):
            new = dict(line.split("=", 1) for line in out.splitlines() if "=" in line) if code == 0 else {}
            if new != self.status:
                self.status = new
                self.changed()
            running = new.get("state") == "RUNNING"
            # doctor's verdict is about the sandbox as it was: rerun it when
            # it starts, stops or gets another version.
            seen = (new.get("state"), new.get("applied"), new.get("installed"))
            if self.seen is not None and seen != self.seen:
                self.doctor_due = time.monotonic() + 60
                self.doctor_stale = True
                if self.doctor_ok is not None:
                    self.doctor_ok = None
                    self.changed()
            self.seen = seen
            if running and not self.doctor_running and time.monotonic() >= self.doctor_due:
                self.run_doctor()

        run([T3_SANDBOX, "_status"], done)
        return True

    def run_doctor(self):
        self.doctor_running = True
        self.doctor_stale = False

        def done(code, _):
            self.doctor_running = False
            # Its verdict is on the sandbox before the change, whose own
            # check is already due.
            if self.doctor_stale:
                return
            self.doctor_ok = code == 0
            self.doctor_due = time.monotonic() + (DOCTOR_EVERY if self.doctor_ok else DOCTOR_RETRY)
            self.changed()

        run([T3_SANDBOX, "doctor"], done)

    # Menu actions.

    def open_t3(self):
        url = self.status.get("url")
        if self.status.get("state") != "RUNNING":
            return notify("The sandbox isn't running", "Run t3-sandbox up, or click Update when it shows.")
        if not url:
            return notify("The sandbox isn't on the tailnet yet", "Run t3-sandbox up.")
        host = url.split("/")[2]
        # Straight to the sandbox: through a proxy, a connection would say
        # nothing about the tailnet.
        client = Gio.SocketClient(timeout=5, enable_proxy=False)

        def done(c, result):
            try:
                c.connect_to_host_finish(result).close()
            except GLib.Error:
                return notify(f"Can't reach {url}", "This computer couldn't connect to the sandbox. Is Tailscale on here?")
            try:
                Gio.AppInfo.launch_default_for_uri(url, None)
            except GLib.Error as e:
                notify("Couldn't open a browser", f"{url}: {e.message}")

        client.connect_to_host_async(host, 443, None, done)

    def update(self):
        if self.status.get("update") == "release":
            self.terminal("bash", os.path.join(HERE, "upgrade.sh"), "run", T3_SANDBOX)
        else:
            self.terminal(T3_SANDBOX, "up", "--no-prompt")

    def doctor(self):
        self.terminal(T3_SANDBOX, "doctor")

    def pair(self):
        def done(code, out):
            lines = out.strip().splitlines()
            last = lines[-1] if lines else "no output"
            if code != 0:
                return notify("Couldn't make a pairing link", last)
            if copy(last):
                notify("Pairing link copied", "Paste it into T3 on your device within 15 minutes.")
            else:
                notify("Couldn't copy the pairing link", f"Install wl-clipboard or xclip, or paste this into T3: {last}")

        run([T3_SANDBOX, "pair"], done)

    def quit(self):
        loop.quit()

    def terminal(self, *cmd):
        # Holds the window open, so the output can be read.
        argv = ["bash", "-c", '"$@"; echo; read -rp "Press Enter to close. " _', "t3-sandbox", *cmd]
        for name, before in TERMINALS:
            path = shutil.which(name)
            if not path:
                continue
            try:
                proc = Gio.Subprocess.new([path, *before, *argv], Gio.SubprocessFlags.NONE)
            except GLib.Error:
                continue
            # When it closes, see what it changed. Terminals that hand the
            # window to a server return at once; the next poll catches up.
            proc.wait_async(None, lambda *_: self.after_terminal())
            return
        notify("No terminal found", "Run in a terminal: t3-sandbox " + " ".join(cmd[1:]))

    def after_terminal(self):
        self.doctor_due = time.monotonic()
        self.poll()

    # D-Bus.

    def on_item_get(self, conn, sender, path, iface, prop):
        return {
            "Category": GLib.Variant("s", "ApplicationStatus"),
            "Id": GLib.Variant("s", "t3-sandbox"),
            "Title": GLib.Variant("s", "t3-sandbox"),
            "Status": GLib.Variant("s", "Active"),
            "IconName": GLib.Variant("s", self.icon()),
            "IconThemePath": GLib.Variant("s", ICONS),
            "ToolTip": GLib.Variant("(sa(iiay)ss)", ("", [], "t3-sandbox", "\n".join(self.lines()))),
            # Left click opens the menu too.
            "ItemIsMenu": GLib.Variant("b", True),
            "Menu": GLib.Variant("o", "/MenuBar"),
        }[prop]

    def on_item_call(self, conn, sender, path, iface, method, params, invocation):
        invocation.return_value(None)

    def on_menu_get(self, conn, sender, path, iface, prop):
        return {
            "Version": GLib.Variant("u", 3),
            "TextDirection": GLib.Variant("s", "ltr"),
            "Status": GLib.Variant("s", "normal"),
            "IconThemePath": GLib.Variant("as", []),
        }[prop]

    def props(self, item_id):
        if item_id == 0:
            return {"children-display": GLib.Variant("s", "submenu")}
        for i, label, action in self.items():
            if i == item_id:
                if label is None:
                    return {"type": GLib.Variant("s", "separator")}
                return {"label": GLib.Variant("s", label), "enabled": GLib.Variant("b", action is not None)}
        return {}

    def on_menu_call(self, conn, sender, path, iface, method, params, invocation):
        args = params.unpack()
        if method == "GetLayout":
            parent = args[0]
            children = [GLib.Variant("(ia{sv}av)", (i, self.props(i), [])) for i, _, _ in self.items()] if parent == 0 else []
            result = GLib.Variant("(u(ia{sv}av))", (self.revision, (parent, self.props(parent), children)))
        elif method == "GetGroupProperties":
            ids = args[0] or [i for i, _, _ in self.items()]
            result = GLib.Variant("(a(ia{sv}))", ([(i, self.props(i)) for i in ids],))
        elif method == "GetProperty":
            value = self.props(args[0]).get(args[1])
            if value is None:
                return invocation.return_dbus_error("com.canonical.dbusmenu.UnknownProperty", args[1])
            result = GLib.Variant("(v)", (value,))
        elif method in ("Event", "EventGroup"):
            events = [args] if method == "Event" else args[0]
            actions = {i: action for i, _, action in self.items()}
            for item_id, event, *_ in events:
                if event == "clicked" and actions.get(item_id):
                    # After the reply, so the panel isn't kept waiting.
                    GLib.idle_add(actions[item_id])
            result = None if method == "Event" else GLib.Variant("(ai)", ([],))
        elif method == "AboutToShow":
            result = GLib.Variant("(b)", (False,))
        else:  # AboutToShowGroup
            result = GLib.Variant("(aiai)", ([], []))
        invocation.return_value(result)

    def on_watcher(self, conn, name, owner):
        # Again each time the watcher appears, as when the panel restarts.
        conn.call(
            "org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher", "org.kde.StatusNotifierWatcher",
            "RegisterStatusNotifierItem", GLib.Variant("(s)", (ITEM_NAME,)), None, Gio.DBusCallFlags.NONE, -1, None,
            None,
        )
        self.registered = True


def run(argv, done):
    """Runs argv without waiting, then calls done(exit code, output)."""
    try:
        proc = Gio.Subprocess.new(argv, Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_MERGE)
    except GLib.Error as e:
        return done(127, e.message)

    def finish(p, result):
        try:
            _, out, _ = p.communicate_utf8_finish(result)
        except GLib.Error as e:
            out = e.message
        done(p.get_exit_status() if p.get_if_exited() else 1, out or "")

    proc.communicate_utf8_async(None, None, finish)


def notify(summary, body):
    bus.call(
        "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify",
        GLib.Variant("(susssasa{sv}i)", ("t3-sandbox", 0, "t3-sandbox", summary, body, [], {}, -1)),
        None, Gio.DBusCallFlags.NONE, -1, None, None,
    )


def copy(text):
    """Puts text on the clipboard. The tray has no window, which Wayland
    requires for owning the clipboard, so this goes through tools that can:
    wl-copy, KDE's Klipper, then the X11 ones, which XWayland passes on."""
    tools = [["wl-copy"]] if os.environ.get("WAYLAND_DISPLAY") else []
    tools += ["klipper", ["xclip", "-selection", "clipboard"], ["xsel", "--clipboard", "--input"]]
    for tool in tools:
        try:
            if tool == "klipper":
                bus.call_sync(
                    "org.kde.klipper", "/klipper", "org.kde.klipper.klipper", "setClipboardContents",
                    GLib.Variant("(s)", (text,)), None, Gio.DBusCallFlags.NONE, 2000, None,
                )
                return True
            if shutil.which(tool[0]):
                # These fork to serve the clipboard, so their output isn't
                # waited on.
                subprocess.run(tool, input=text.encode(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                               timeout=5, check=True)
                return True
        except (GLib.Error, subprocess.SubprocessError, OSError):
            continue
    return False


def request_name(name):
    # DO_NOT_QUEUE (4); 1 means this process now owns it.
    reply = bus.call_sync(
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
        GLib.Variant("(su)", (name, 4)), None, Gio.DBusCallFlags.NONE, -1, None,
    )
    return reply.unpack()[0] == 1


# No desktop session, as over SSH: nothing to show.
if not (os.environ.get("WAYLAND_DISPLAY") or os.environ.get("DISPLAY")):
    sys.exit(0)
try:
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
except GLib.Error:
    sys.exit(0)
# One tray per session.
if not request_name("io.github.abdulrahman_aj.T3SandboxTray"):
    sys.exit(0)
ITEM_NAME = f"org.kde.StatusNotifierItem-{os.getpid()}-1"
request_name(ITEM_NAME)

tray = Tray(bus)
node = Gio.DBusNodeInfo.new_for_xml(INTERFACES)
bus.register_object("/StatusNotifierItem", node.interfaces[0], tray.on_item_call, tray.on_item_get, None)
bus.register_object("/MenuBar", node.interfaces[1], tray.on_menu_call, tray.on_menu_get, None)
Gio.bus_watch_name_on_connection(bus, "org.kde.StatusNotifierWatcher", Gio.BusNameWatcherFlags.NONE, tray.on_watcher,
                                 None)
loop = GLib.MainLoop()
GLib.timeout_add_seconds(WATCHER_WAIT, lambda: tray.registered or loop.quit())
tray.poll()
GLib.timeout_add_seconds(STATUS_EVERY, tray.poll)
loop.run()
