#!/usr/bin/env bash
# t3-sandbox-desktop: start, stop or show the on-demand desktop, an XFCE
# session on X display :1 that the user watches and controls through noVNC
# on the tailnet, and agents drive with xdotool. Runs as the agent user;
# `t3-sandbox desktop` on the host calls it, and agents may too.
set -euo pipefail

unit=t3-sandbox-desktop.service
state=${XDG_RUNTIME_DIR:?run as the agent user, as in su - agent}/t3-sandbox-desktop
# Installed on first use rather than by provisioning: about 600 MB that
# sandboxes which never use the desktop don't carry. XFCE's core parts
# without its file manager, whose thumbnailer pulls in Ghostscript.
packages=(tigervnc-standalone-server tigervnc-tools novnc websockify dbus-x11 xfce4-session xfwm4
  xfce4-panel xfdesktop4 xfce4-terminal xdotool scrot)

# Prints the address with the password in the fragment, which browsers
# don't send, so it stays out of logs; noVNC reads it from there.
url() {
  local query dns
  query="vnc.html#autoconnect=1&resize=scale&password=$(cat "$state/password")"
  dns=$(tailscale status --json 2>/dev/null | jq -r 'select(.BackendState == "Running") | .Self.DNSName' || true)
  if [[ -n $dns ]]; then
    echo "https://${dns%.}/desktop/$query"
  else
    echo "Tailscale isn't connected; inside the sandbox only: http://127.0.0.1:6080/$query"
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
    # A new password each start, so an address shared before stops working;
    # kept while it runs, so asking again prints the same address.
    if ! systemctl --user is-active --quiet "$unit"; then
      install -d -m 0700 "$state"
      # 8 characters, the most VNC passwords hold: 48 random bits, URL-safe.
      (umask 077 && head -c 6 /dev/urandom | base64 | tr +/ -_ >"$state/password")
      # Picks up a unit file that provisioning changed.
      systemctl --user daemon-reload
      systemctl --user start "$unit"
    fi
    url
    ;;
  stop) systemctl --user stop "$unit" ;;
  status)
    if systemctl --user is-active --quiet "$unit"; then url; else echo "stopped"; exit 3; fi
    ;;
  *)
    echo "usage: t3-sandbox-desktop [start|stop|status]" >&2
    exit 2
    ;;
esac
