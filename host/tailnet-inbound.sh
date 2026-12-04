#!/usr/bin/env bash
# The host's login is the source of the probe, even if the sandbox was joined by someone else.
set -uo pipefail
login=$(tailscale status --json | jq -r '.User[(.Self.UserID | tostring)].LoginName // empty') 2>/dev/null || login=
echo "This host (Tailscale login: ${login:-unknown}) couldn't reach $1 over the tailnet. Check whether the policy admits this login, and check DNS and routing."
