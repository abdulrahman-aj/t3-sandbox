#!/usr/bin/env bash
# t3-sandbox-desktop: start, stop or show the on-demand desktop, an XFCE
# session on X display :1 that the user watches and controls through noVNC
# on the tailnet, and agents drive with xdotool. Runs as the agent user;
# `t3-sandbox desktop` on the host calls it, and agents may too.
set -euo pipefail

unit=t3-sandbox-desktop.service
# The unit's RuntimeDirectory.
state=${XDG_RUNTIME_DIR:?run as the agent user, as in su - agent}/t3-sandbox-desktop
backend=http://127.0.0.1:6080
# Installed on first use rather than by provisioning: 530 MB that
# sandboxes which never use the desktop don't carry. XFCE's core parts
# without its file manager, whose thumbnailer pulls in Ghostscript.
packages=(tigervnc-standalone-server tigervnc-tools novnc websockify dbus-x11 xfce4-session xfwm4
  xfce4-panel xfdesktop4 xfce4-terminal xdotool scrot)

# The tailnet address is https://$dns/desktop/, beside T3's "/" on the same
# port, so it's reachable wherever T3 is. Empty when Tailscale isn't
# connected (as in the tests), which leaves the desktop local only.
dns=$(tailscale status --json 2>/dev/null | jq -r 'select(.BackendState == "Running") | .Self.DNSName' || true)
dns=${dns%.}
handler() {
  tailscale serve status --json 2>/dev/null |
    jq -r --arg web "$dns:443" '.Web[$web].Handlers["/desktop"].Proxy // empty' 2>/dev/null || true
}
# Serve refuses a write while another client changes its config, so tried
# a few times.
serve() {
  local _
  for _ in 1 2 3; do
    timeout 10 tailscale serve "$@" >/dev/null && return 0
    sleep 1
  done
  return 1
}
# Both run from the unit, so the path follows the desktop however it stops,
# and again from start and stop, which repairs a path the unit failed to
# change.
publish() {
  [[ -z $dns || $(handler) == "$backend" ]] || serve --bg --https=443 --set-path=/desktop "$backend"
}
unpublish() {
  [[ -z $dns || -z $(handler) ]] || serve --https=443 --set-path=/desktop off
}

# Prints the address with the password in the fragment, which browsers
# don't send, so it stays out of logs; noVNC reads it from there.
url() {
  local query
  query="vnc.html#autoconnect=1&resize=scale&password=$(cat "$state/password")"
  if [[ -z $dns ]]; then
    echo "Tailscale isn't connected; inside the sandbox only: $backend/$query"
  elif [[ $(handler) == "$backend" ]]; then
    echo "https://$dns/desktop/$query"
  else
    echo "Tailscale Serve didn't publish it (run this again to retry); inside the sandbox only: $backend/$query"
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
    publish || true
    url
    ;;
  stop)
    systemctl --user stop "$unit"
    # A path left behind would publish whatever takes the port next.
    if ! unpublish; then
      echo "Tailscale Serve still has /desktop; run this again, or: tailscale serve --https=443 --set-path=/desktop off" >&2
      exit 1
    fi
    ;;
  status)
    if systemctl --user is-active --quiet "$unit"; then url; else echo "stopped"; exit 3; fi
    ;;
  # For the unit only.
  _publish) publish ;;
  _stopped)
    # XFCE apps that agents start from their own shells reach the agent's
    # shared session bus, which starts xfconfd for them; it would outlive
    # the desktop. Only after a desktop that ran, and harmless to anything
    # else using it: the bus starts it again on the next request.
    [[ ! -e $state/started ]] || pkill -u "$(id -u)" -x xfconfd || true
    unpublish
    ;;
  *)
    echo "usage: t3-sandbox-desktop [start|stop|status]" >&2
    exit 2
    ;;
esac
