#!/usr/bin/env bash
# Publish T3 to the tailnet on 443 with Tailscale Serve, and remove the
# desktop that older versions served beside it at /desktop. The mesh
# (T3_SANDBOX_MESH) lets other sandboxes reach 443, and the desktop has a
# port of its own now (sandbox/desktop.sh), which the tailnet policy keeps to
# your devices. Fails when it can't tell that the old handler is gone, so
# `up` can't finish with it still published. Runs as the agent user, from
# host/connect.sh.
set -euo pipefail

tailscale serve --bg --https=443 http://127.0.0.1:3773
unreadable() {
  echo "Couldn't read Tailscale Serve's config to check that the old desktop is off 443; run t3-sandbox up again, or: tailscale serve --https=443 --set-path=/desktop off" >&2
  exit 1
}
json=$(tailscale serve status --json) || unreadable
# On 443 only, which the removal below acts on: a /desktop of the user's own
# on another port isn't this one. jq -e exits 1 for false and higher when
# the status isn't JSON.
found=0
jq -e 'any(.Web // {} | to_entries[] | select(.key | endswith(":443")) | .value; .Handlers // {} | has("/desktop"))' \
  <<<"$json" >/dev/null || found=$?
case $found in
  0) tailscale serve --https=443 --set-path=/desktop off ;;
  1) ;;
  *) unreadable ;;
esac
