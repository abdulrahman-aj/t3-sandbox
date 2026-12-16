#!/usr/bin/env bash
# Print a one-time link that pairs T3 with this sandbox, and nothing else.
# bin/t3-sandbox runs it as the agent user, for `up` and `pair`. Not
# `t3 pair --tailscale`, which also prints an app link, the token and a QR
# code: one link is all you need, and it's the one to paste.
set -euo pipefail

# The tailnet address that host/connect.sh publishes T3 at with Serve.
dns=$(tailscale status --json | jq -r '.Self.DNSName // empty')
[[ -n $dns ]] || { echo "the sandbox isn't on the tailnet: run t3-sandbox up" >&2; exit 1; }
t3 auth pairing create --json --ttl 15m --base-url "https://${dns%.}/" | jq -er .pairUrl
# probe reduced-tier PR check
