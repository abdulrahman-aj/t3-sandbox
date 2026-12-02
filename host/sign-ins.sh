#!/usr/bin/env bash
# The agents' sign-ins, which happen in T3 rather than here, so `up` never
# stops for one.
#
# Usage: sign-ins.sh NAME AGENTS up      (copy what's safe to copy, then say where to sign in the rest)
#        sign-ins.sh NAME AGENTS doctor  (a line per agent for `t3-sandbox doctor`; never fails)
set -euo pipefail
# Nothing here may wait for an answer. incus exec forwards stdin, so this
# also keeps a sign-in command from reading the terminal.
exec </dev/null

name=${1:?usage: sign-ins.sh NAME AGENTS up|doctor}
agents=${2:?usage: sign-ins.sh NAME AGENTS up|doctor}
mode=${3:?usage: sign-ins.sh NAME AGENTS up|doctor}
as_agent() { incus exec "$name" -- su - agent -c "$1" >/dev/null 2>&1; }
IFS=', ' read -ra agents <<<"$agents"
in_settings="from $name's Settings → Providers in T3"
# T3 has no sign-in for OpenCode, but its terminal runs in the sandbox.
in_terminal="from a terminal in T3 (Ctrl+J in a thread on $name): opencode auth login 'OpenCode Go'"

# Sets label and where (to sign in) for an agent; returns whether it's signed in.
signed_in() {
  where=$in_settings
  case $1 in
    claude) label=Claude && as_agent 'claude auth status' ;;
    codex) label=Codex && as_agent 'codex login status' ;;
    # agy's login lives in a profile private to T3, so only T3 knows; this
    # reads the provider status T3 last cached. Internal file: if T3 moves
    # it, this reports agy signed out.
    agy) label=Antigravity && as_agent 'jq -e ".auth.status == \"authenticated\"" ~/.t3/caches/antigravity.json' ;;
    opencode) label='OpenCode Go' where=$in_terminal && as_agent 'opencode auth list | grep -q "OpenCode Go"' ;;
    # A typo that `up` would have rejected; doctor doesn't check names.
    *) label=$1 && return 1 ;;
  esac
}

case $mode in
  up)
    # Claude and Codex subscriptions rotate their refresh tokens, so a copy
    # would sign this host (or the sandbox) out; each signs in on its own.
    # OpenCode Go is a fixed API key, so copying this host's is safe.
    if [[ " ${agents[*]} " == *" opencode "* ]] && ! signed_in opencode &&
      command -v opencode >/dev/null && opencode auth list 2>/dev/null | grep -q 'OpenCode Go'; then
      # On failure, the line below says how to sign in instead.
      opencode auth export 'OpenCode Go' | incus exec "$name" -- su - agent -c 'opencode auth import' ||
        echo "Couldn't copy this host's OpenCode Go key" >&2
    fi
    # One line for the agents T3's settings sign in, one for OpenCode Go.
    list='' opencode=''
    for agent in "${agents[@]}"; do
      signed_in "$agent" && continue
      if [[ $agent == opencode ]]; then opencode=1; else list+="$label, "; fi
    done
    echo
    [[ -z $list ]] || echo "Sign in to ${list%, } $in_settings."
    [[ -z $opencode ]] || echo "Sign in to OpenCode Go $in_terminal"
    ;;
  doctor)
    # Information only: sign-ins happen in T3, so a signed-out agent isn't
    # something wrong with the sandbox.
    for agent in "${agents[@]}"; do
      if signed_in "$agent"; then
        echo "ok    $label is signed in"
      else
        echo "info  $label isn't signed in  ->  sign in $where"
      fi
    done
    ;;
  *)
    echo "usage: sign-ins.sh NAME AGENTS up|doctor" >&2
    exit 2
    ;;
esac
