#!/usr/bin/env bash
# The desktop's processes, run by t3-sandbox-desktop.service: the X server,
# noVNC's bridge, then the XFCE session. systemd stops them all together.
set -euo pipefail

state=$XDG_RUNTIME_DIR/t3-sandbox-desktop
export DISPLAY=:1
# Ready is this script's call, once XFCE is up; Xvnc would otherwise report
# it as soon as it listens.
notify=$NOTIFY_SOCKET
unset NOTIFY_SOCKET

# Xvnc is the X server and the VNC server in one process. Fixed size, so
# agents' screen coordinates don't change when a viewer resizes its window
# (noVNC scales instead); 1280x800 is about what vision models take in
# without downscaling. Shared, so the user and agents use the same session.
# The password stops other tailnet users; -localhost keeps VNC itself off
# every network, since only websockify connects to it.
tigervncpasswd -f <"$state/password" >"$state/passwd"
Xvnc "$DISPLAY" -geometry 1280x800 -depth 24 -desktop t3-sandbox -AlwaysShared \
  -localhost -rfbport 5901 -SecurityTypes VncAuth -rfbauth "$state/passwd" &
timeout 10 sh -c 'until xdotool getdisplaygeometry >/dev/null 2>&1; do sleep 0.1; done'

# noVNC's page and its WebSocket-to-VNC bridge, on loopback; tailscale serve
# publishes it (see the unit).
websockify --web /usr/share/novnc 127.0.0.1:6080 127.0.0.1:5901 &
timeout 10 sh -c 'until curl -fso /dev/null http://127.0.0.1:6080/vnc.html; do sleep 0.1; done'

# Its own session bus: on the user manager's shared one, XFCE would push
# DISPLAY into the environment of the agent's other services.
unset DBUS_SESSION_BUS_ADDRESS
dbus-launch --exit-with-session startxfce4 &
# Up once the desktop window is mapped. It paints a moment later, which
# AGENTS.md tells agents to wait for.
timeout 30 sh -c 'until xdotool search --onlyvisible --class xfdesktop >/dev/null 2>&1; do sleep 0.2; done'
NOTIFY_SOCKET=$notify systemd-notify --ready
# Logging out of XFCE ends the session, and with it the service.
wait $!
