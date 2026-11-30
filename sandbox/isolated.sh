#!/usr/bin/env bash
# Smoke check: exit 1, naming them, if this sandbox can connect to other
# tailnet devices on SSH or HTTPS; exit 2 if it can't tell. Passing proves
# little (a firewall or a lost packet also times out, and other ports go
# untried); the tailnet policy's test is what enforces isolation. Run by
# `t3-sandbox doctor` and `t3-sandbox up`.
set -uo pipefail

# Separate steps, so a failed lookup exits 2 instead of probing nothing and
# passing.
json=$(tailscale status --json) || { echo "can't read tailscale status" >&2; exit 2; }
peers=$(jq -r '.Peer // {} | .[] | select(.Online) | .HostName as $h | .TailscaleIPs[] | "\(.) \($h)"' <<<"$json") ||
  { echo "can't list tailnet devices" >&2; exit 2; }

# Tailscale drops packets its policy denies, so a blocked connection times out
# (124). A connection, or a refusal, means the policy let it through.
reached=0
while read -r ip host; do
  [[ -n $ip ]] || continue
  for port in 22 443; do
    # shellcheck disable=SC2016 # the inner bash's arguments
    timeout 3 bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$ip" "$port" 2>/dev/null
    if [[ $? != 124 ]]; then
      echo "reaches $host ($ip) on port $port"
      reached=1
    fi
  done
done <<<"$peers"
exit $reached
