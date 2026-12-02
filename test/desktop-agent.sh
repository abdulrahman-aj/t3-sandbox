#!/usr/bin/env bash
# What an agent does with the desktop, as the t3-sandbox skill tells it to:
# click into a terminal, type a command, and take a screenshot. Runs in the
# sandbox as the agent user, with the desktop started; test/host-setup.sh
# runs it.
set -euo pipefail

export DISPLAY=:1
curl -fsS -o /dev/null http://127.0.0.1:6080/vnc.html

# Detached, as agents start apps: holding this output open would keep the
# caller waiting.
setsid -f xfce4-terminal --geometry 80x20+100+100 >/dev/null 2>&1
timeout 30 sh -c 'until xdotool search --onlyvisible --class xfce4-terminal >/dev/null; do sleep 0.2; done'
# Inside the terminal window, to focus it the way an agent would.
xdotool mousemove 400 250 click 1
mark=/tmp/desktop-typed-$$
xdotool type --delay 20 "touch $mark"
xdotool key Return
timeout 10 sh -c "until [ -e $mark ]; do sleep 0.2; done"

# An all-black 1280x800 screen compresses to a few KB; the panel, icons and
# terminal take it well past this. Retried: XFCE paints a moment after
# input, as the t3-sandbox skill warns agents.
shot=/tmp/desktop-$$.png
for _ in {1..20}; do
  scrot -o "$shot"
  size=$(stat -c %s "$shot")
  ((size > 10000)) && break
  sleep 0.5
done
((size > 10000)) || { echo "screenshot is $size bytes: blank screen?" >&2; exit 1; }
echo desktop-ok
