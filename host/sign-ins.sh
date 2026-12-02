#!/usr/bin/env bash
# The agents' sign-ins, which happen in T3 rather than here, so `up` never
# stops for one.
#
# Usage: sign-ins.sh NAME AGENTS up PATH  (copy what's safe to copy, then say how to sign in the rest)
#        sign-ins.sh NAME AGENTS doctor   (a line per agent for `t3-sandbox doctor`; never fails)
# AGENTS is comma-separated. PATH is yours: the first `up` runs this through
# sudo, whose secure_path would hide an opencode that mise installed.
set -euo pipefail
# Nothing here may wait for an answer. incus exec forwards stdin, so this
# also keeps a sign-in command from reading the terminal.
exec </dev/null

usage='usage: sign-ins.sh NAME AGENTS up PATH | NAME AGENTS doctor'
name=${1:?$usage}
agents=${2:?$usage}
mode=${3:?$usage}
as_agent() { incus exec "$name" -- su - agent -c "$1"; }
IFS=, read -ra agents <<<"$agents"

# How T3 v0.1.13 signs each agent in. Its settings sign in only Antigravity:
# for Codex they offer "Connect with ChatGPT", which swaps mise's codex for
# one T3 downloads and manages. The rest sign in from T3's terminal, which
# runs in the sandbox; --device-auth because the browser isn't there.
# Sets label, and command (empty for Antigravity).
describe() {
  case $1 in
    claude) label=Claude command='claude auth login' ;;
    codex) label=Codex command='codex login --device-auth' ;;
    agy) label=Antigravity command='' ;;
    opencode) label='OpenCode Go' command="opencode auth login 'OpenCode Go'" ;;
    # A typo that `up` would have rejected; doctor doesn't check names.
    *) label=$1 command='' ;;
  esac
}

# The sign-in state T3 last saw (authenticated, unauthenticated or unknown),
# from the status it caches per provider. That's what matters, and the CLIs
# can't always tell: agy's login lives in a profile private to T3, and T3
# keeps its own Codex login if you connect ChatGPT in its settings. Internal
# files: if T3 moves them, this says unknown.
t3_sees() {
  local id
  case $1 in
    claude) id=claudeAgent ;;
    agy) id=antigravity ;;
    *) id=$1 ;;
  esac
  as_agent "jq -r '.auth.status // \"unknown\"' ~/.t3/caches/$id.json 2>/dev/null || echo unknown"
}

case $mode in
  up)
    PATH=${4:?$usage}
    # Claude and Codex subscriptions rotate their refresh tokens, so a copy
    # would sign this host (or the sandbox) out; each signs in on its own.
    # OpenCode Go is a fixed API key, so copying this host's is safe.
    sandbox_go=
    if [[ " ${agents[*]} " == *" opencode "* ]]; then
      as_agent 'opencode auth list 2>/dev/null | grep -q "OpenCode Go"' && sandbox_go=1
      # Not grep -q: pipefail would fail the pipeline if opencode got SIGPIPE.
      if [[ -z $sandbox_go ]] && command -v opencode >/dev/null &&
        opencode auth list 2>/dev/null | grep 'OpenCode Go' >/dev/null; then
        # The import reports its count on stderr, so that's shown only on
        # failure. Then the lines below say how to sign in instead.
        if err=$(opencode auth export 'OpenCode Go' | incus exec "$name" -- su - agent -c 'opencode auth import' 2>&1 >/dev/null); then
          sandbox_go=1
        else
          echo "Couldn't copy this host's OpenCode Go key: $err" >&2
        fi
      fi
    fi
    # The OpenCode Go key, just copied, is checked directly: T3 sees it only
    # at its next provider check.
    settings='' commands=()
    for agent in "${agents[@]}"; do
      describe "$agent"
      if [[ $agent == opencode ]]; then
        [[ -n $sandbox_go ]] && continue
      elif [[ $(t3_sees "$agent") == authenticated ]]; then
        continue
      fi
      if [[ -n $command ]]; then commands+=("  $command"); else settings=$label; fi
    done
    echo
    [[ -z $settings ]] || echo "Sign in to $settings from $name's Settings → Providers in T3."
    if ((${#commands[@]})); then
      echo "In a terminal in T3 (Ctrl+J in a thread on $name), sign in with:"
      printf '%s\n' "${commands[@]}"
    fi
    ;;
  doctor)
    # Information only: sign-ins happen in T3, so a signed-out agent isn't
    # something wrong with the sandbox.
    for agent in "${agents[@]}"; do
      describe "$agent"
      if [[ -n $command ]]; then
        how="run $command in a terminal in T3 (Ctrl+J in a thread on $name)"
      else
        how="sign in from $name's Settings → Providers in T3"
      fi
      case $(t3_sees "$agent") in
        authenticated) echo "ok    $label is signed in, as T3 last saw" ;;
        unauthenticated) echo "info  $label isn't signed in, as T3 last saw  ->  $how" ;;
        *) echo "info  $label: T3 hasn't reported a sign-in  ->  $how" ;;
      esac
    done
    ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac
