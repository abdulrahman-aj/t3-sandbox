#!/usr/bin/env bash
# Sign the sandbox's agents in. Interactive; skips agents already signed in.
set -euo pipefail

name=${1:?usage: login.sh NAME}
as_agent() { incus exec "$name" -- su - agent -c "$1"; }
as_agent_tty() { incus exec -t "$name" -- su - agent -c "$1"; }

# Subscription logins rotate their refresh tokens, so the sandbox gets its own
# rather than a copy that would sign this host (or the sandbox) out.
as_agent 'claude auth status >/dev/null 2>&1' || as_agent_tty 'claude auth login'
as_agent 'codex login status >/dev/null 2>&1' || as_agent_tty 'codex login --device-auth'

# OpenCode Go is a fixed API key, so copying this host's is safe.
sandbox_has_go() { as_agent 'opencode auth list 2>/dev/null | grep -q "OpenCode Go"'; }
if ! sandbox_has_go; then
  if command -v opencode >/dev/null && opencode auth list 2>/dev/null | grep -q 'OpenCode Go'; then
    opencode auth export 'OpenCode Go' | as_agent 'opencode auth import'
  else
    as_agent_tty "opencode auth login 'OpenCode Go'"
  fi
  sandbox_has_go || { echo "OpenCode Go isn't signed in" >&2; exit 1; }
fi

cat <<'EOF'

Antigravity: T3 gives agy a private profile, so sign it in from T3 itself:
open t3-sandbox's Settings → Providers → Antigravity → Sign in.
EOF
