#!/usr/bin/env bash
# Exit 1, naming them, if this sandbox can connect to other tailnet devices
# on SSH or HTTPS. Run by `t3-sandbox doctor`.
set -uo pipefail

# Tailscale drops packets its policy denies, so a blocked connection times out
# (124). A connection, or a refusal, means the policy let it through.
reached=0
while read -r ip host; do
  for port in 22 443; do
    timeout 3 bash -c "exec 3<>/dev/tcp/$ip/$port" 2>/dev/null
    if [[ $? != 124 ]]; then
      echo "reaches $host ($ip) on port $port"
      reached=1
    fi
  done
done < <(tailscale status --json | jq -r '.Peer // {} | .[] | select(.Online) | "\(.TailscaleIPs[0]) \(.HostName)"')
exit $reached
