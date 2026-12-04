#!/usr/bin/env bash
# The desktop's processes, run by t3-sandbox-desktop.service: the X server,
# noVNC's bridge, then the XFCE session. systemd stops them all together.
set -euo pipefail

state=$RUNTIME_DIRECTORY
export DISPLAY=:1
# Ready is this script's call, once XFCE is up; Xvnc would otherwise report
# it as soon as it listens.
notify=$NOTIFY_SOCKET
unset NOTIFY_SOCKET

# Fail rather than let agents drive, or the tailnet reach, another program
# that holds the display or the port, such as an agent's own Xvfb or server.
if xdotool getdisplaygeometry >/dev/null 2>&1 || curl -so /dev/null http://127.0.0.1:6080/; then
  echo "display $DISPLAY or port 6080 is already in use" >&2
  exit 1
fi
# Tells the unit's cleanup that this desktop ran (desktop.sh _stopped).
touch "$state/started"

# A new password each start, so an address shared before stops working.
# Made here, once per start, so callers that start the unit at the same time
# all print the one Xvnc uses. 8 characters, the most a VNC password holds:
# 48 random bits, URL-safe.
(umask 077 && head -c 6 /dev/urandom | base64 | tr +/ -_ >"$state/password")
tigervncpasswd -f <"$state/password" >"$state/passwd"

# Xvnc is the X server and the VNC server in one process. Fixed size, so
# agents' screen coordinates don't change: noVNC scales to the window, and
# a viewer can't resize the screen. 1280x800 is about what vision models take
# in without downscaling. Shared, so the user and agents use the same
# session. The password stops other tailnet users; -localhost keeps VNC
# itself off every network, since only websockify connects to it.
Xvnc "$DISPLAY" -geometry 1280x800 -depth 24 -desktop t3-sandbox -AlwaysShared -AcceptSetDesktopSize=0 \
  -localhost -rfbport 5901 -SecurityTypes VncAuth -rfbauth "$state/passwd" &
xvnc=$!
timeout 10 sh -c 'until xdotool getdisplaygeometry >/dev/null 2>&1; do sleep 0.1; done'

# noVNC's page and its WebSocket-to-VNC bridge, on loopback; tailscale serve
# publishes it (see the unit).
websockify --web /usr/share/novnc 127.0.0.1:6080 127.0.0.1:5901 &
websockify=$!
timeout 10 sh -c 'until curl -fso /dev/null http://127.0.0.1:6080/vnc.html; do sleep 0.1; done'

# Its own session bus: on the user manager's shared one, XFCE's startup
# would put DISPLAY into the environment of the agent's other services.
unset DBUS_SESSION_BUS_ADDRESS
dbus-launch --exit-with-session startxfce4 &
session=$!
# Up once the desktop window is mapped. It paints a moment later, which
# the t3-sandbox skill tells agents to wait for.
timeout 30 sh -c 'until xdotool search --onlyvisible --class xfdesktop >/dev/null 2>&1; do sleep 0.2; done'
NOTIFY_SOCKET=$notify systemd-notify --ready

# Ends when any part does (logging out of XFCE, or Xvnc or websockify
# exiting); systemd then stops the rest and unpublishes the tailnet port.
wait -n "$xvnc" "$websockify" "$session"
