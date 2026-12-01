#!/usr/bin/env bash
# t3-sandbox-desktop: start, stop or show the on-demand desktop, an XFCE
# session on X display :1 that the user watches and controls through noVNC
# on the tailnet, and agents drive with xdotool. Runs as the agent user;
# `t3-sandbox desktop` on the host calls it, and agents may too.
set -euo pipefail

unit=t3-sandbox-desktop.service
# The unit's RuntimeDirectory.
state=${XDG_RUNTIME_DIR:?run as the agent user, as in su - agent}/t3-sandbox-desktop
# Installed on first use rather than by provisioning: 530 MB that
# sandboxes which never use the desktop don't carry. XFCE's core parts
# without its file manager, whose thumbnailer pulls in Ghostscript.
packages=(tigervnc-standalone-server tigervnc-tools novnc websockify dbus-x11 xfce4-session xfwm4
  xfce4-panel xfdesktop4 xfce4-terminal xdotool scrot)

# Prints the address with the password in the fragment, which browsers
# don't send, so it stays out of logs; noVNC reads it from there. The
# tailnet address only once Serve has the path, since the unit carries on
# without it.
published() {
  tailscale serve status --json 2>/dev/null | jq -e 'any(.Web[]?; .Handlers["/desktop"] != null)' >/dev/null
}
url() {
  local query dns
  query="vnc.html#autoconnect=1&resize=scale&password=$(cat "$state/password")"
  dns=$(tailscale status --json 2>/dev/null | jq -r 'select(.BackendState == "Running") | .Self.DNSName' || true)
  if [[ -z $dns ]]; then
    echo "Tailscale isn't connected; inside the sandbox only: http://127.0.0.1:6080/$query"
  elif published; then
    echo "https://${dns%.}/desktop/$query"
  else
    echo "Tailscale Serve didn't publish it (journalctl --user -u $unit); inside the sandbox only: http://127.0.0.1:6080/$query"
  fi
}

case ${1:-start} in
  start)
    # dpkg-query lists only the packages it knows, so count the installed ones.
    installed=$(dpkg-query -W -f '${db:Status-Status}\n' "${packages[@]}" 2>/dev/null | grep -cx installed || true)
    if ((installed < ${#packages[@]})); then
      echo "Installing the desktop's packages (first use only)..." >&2
      sudo apt-get update -q >&2
      # Waits for an apt run of the nightly update or an agent instead of
      # failing on its lock.
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q -o DPkg::Lock::Timeout=600 \
        --no-install-recommends "${packages[@]}" >&2
    fi
    # Reloads only when stopped, to pick up a unit file that provisioning
    # changed. Start waits for a start already under way, so callers at the
    # same time all get the password it made.
    systemctl --user is-active --quiet "$unit" || systemctl --user daemon-reload
    systemctl --user start "$unit"
    url
    ;;
  stop)
    systemctl --user stop "$unit"
    # The unit removes the path on stop but carries on if that fails; a
    # path left behind would publish whatever takes port 6080 next.
    if published; then
      echo "Tailscale Serve still has /desktop; remove it: tailscale serve --https=443 --set-path=/desktop off" >&2
      exit 1
    fi
    ;;
  status)
    if systemctl --user is-active --quiet "$unit"; then url; else echo "stopped"; exit 3; fi
    ;;
  *)
    echo "usage: t3-sandbox-desktop [start|stop|status]" >&2
    exit 2
    ;;
esac
