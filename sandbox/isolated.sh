#!/usr/bin/env bash
# Smoke check: exit 1, naming them, if this sandbox can connect to other
# tailnet devices on SSH or HTTPS; exit 2 if it can't tell. Passing proves
# little (a firewall or a lost packet also times out, and other ports go
# untried); the tailnet policy's test is what enforces isolation. Run by
# `t3-sandbox doctor` and `t3-sandbox up`, which pass MESH: 1 when the host
# sets T3_SANDBOX_MESH=1, whose policy lets sandboxes reach each other's T3
# on 443. Host settings aren't visible in here, hence the argument.
# Usage: isolated.sh [MESH]
set -uo pipefail

mesh=${1:-}

# Separate steps, so a failed lookup exits 2 instead of probing nothing and
# passing.
json=$(tailscale status --json) || { echo "can't read tailscale status" >&2; exit 2; }
# The tag before the name, which may have spaces.
peers=$(jq -r '.Peer // {} | .[] | select(.Online) | .HostName as $h | (.Tags // [] | index("tag:t3-sandbox") != null) as $s
  | .TailscaleIPs[] | "\(.) \($s) \($h)"' <<<"$json") ||
  { echo "can't list tailnet devices" >&2; exit 2; }

# Tailscale drops packets its policy denies, so a blocked connection times out
# (124). A connection, or a refusal, means the policy let it through. Any
# other failure (no route, timeout itself failing) can't tell either way.
reached=0 unsure=0
while read -r ip sandbox host; do
  [[ -n $ip ]] || continue
  for port in 22 443; do
    [[ $mesh == 1 && $sandbox == true && $port == 443 ]] && continue
    # C locale, for bash's English error message.
    # shellcheck disable=SC2016 # the inner bash's arguments
    err=$(LC_ALL=C timeout 3 bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$ip" "$port" 2>&1)
    status=$?
    if ((status == 0)) || [[ $err == *"Connection refused"* ]]; then
      echo "reaches $host ($ip) on port $port"
      reached=1
    elif ((status != 124)); then
      echo "can't probe $host ($ip) on port $port: ${err:-exit $status}" >&2
      unsure=1
    fi
  done
done <<<"$peers"
((reached)) && exit 1
((unsure)) && exit 2
exit 0
