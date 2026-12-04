#!/usr/bin/env bash
# Run in the sandbox that issues the code. The desktop used to share 443,
# and Funnel would expose a pairing endpoint outside the tailnet policy.
set -euo pipefail

tailscale serve status --json | jq -e '
  select(type == "object") |
  [., (.Foreground // {} | .[])] |
  all(.[];
    ((.TCP["443"].TCPForward // "") == "") and
    ((.Services // {} | length) == 0) and
    (any(.AllowFunnel // {} | .[]; . == true) | not) and
    (any(.Web // {} | to_entries[] | select(.key | endswith(":443")) | .value.Handlers // {} | keys[]; . != "/") | not)
  )
' >/dev/null
exec "$HOME/.local/bin/t3" auth pairing create --json --ttl 5m
