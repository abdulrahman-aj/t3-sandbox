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
# for Codex they offer "Continue with ChatGPT", which swaps mise's codex for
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

# Sets state (authenticated, unauthenticated or unknown) and seen, which says
# where that came from.
sign_in() {
  local id
  # T3 says opencode 2.x is signed in whenever it lists models, and it lists
  # free ones with no key at all. So this checks for the key itself.
  if [[ $1 == opencode ]]; then
    # Decided in the sandbox, so a failed incus exec (a stopped sandbox) or
    # opencode reads as unknown: only a listing without the key is signed out.
    # --standalone in the sandbox, which always has a current OpenCode: a
    # private server rather than the shared background service, which can
    # fail to start (sandbox/agents-told.sh says more). Not on this host,
    # whose OpenCode may predate the flag.
    seen=''
    # shellcheck disable=SC2016 # expanded in the sandbox
    state=$(as_agent 'list=$(opencode auth list --standalone 2>/dev/null) || exit 1
      case $list in *"OpenCode Go"*) echo authenticated ;; *) echo unauthenticated ;; esac') ||
      state=unknown
    return 0
  fi
  # The others: the status T3 caches per provider, since the CLIs can't
  # always tell. agy's login lives in a profile private to T3, and T3 keeps
  # its own Codex login if you continue with ChatGPT in its settings.
  # Internal files: if T3 moves them, this says unknown.
  case $1 in
    claude) id=claudeAgent ;;
    agy) id=antigravity ;;
    *) id=$1 ;;
  esac
  seen=', as T3 last saw'
  state=$(as_agent "jq -r '.auth.status // \"unknown\"' ~/.t3/caches/$id.json 2>/dev/null || echo unknown") ||
    state=unknown
}

case $mode in
  up)
    PATH=${4:?$usage}
    # Claude and Codex subscriptions rotate their refresh tokens, so a copy
    # would sign this host (or the sandbox) out; each signs in on its own.
    # OpenCode Go is a fixed API key, so copying this host's is safe.
    if [[ " ${agents[*]} " == *" opencode "* ]] && sign_in opencode && [[ $state != authenticated ]] &&
      command -v opencode >/dev/null &&
      # Not grep -q: pipefail would fail the pipeline if opencode got SIGPIPE.
      opencode auth list 2>/dev/null | grep 'OpenCode Go' >/dev/null; then
      # The import reports its count on stderr, so that's shown only on
      # failure. Then the lines below say how to sign in instead.
      err=$(opencode auth export 'OpenCode Go' | incus exec "$name" -- su - agent -c 'opencode auth import --standalone' 2>&1 >/dev/null) ||
        echo "Couldn't copy this host's OpenCode Go key: $err" >&2
    fi
    settings='' commands=()
    for agent in "${agents[@]}"; do
      describe "$agent"
      sign_in "$agent"
      [[ $state == authenticated ]] && continue
      if [[ -n $command ]]; then commands+=("Sign in to $label: run $command in a terminal in T3 (Ctrl+J in a thread on $name)."); else settings=$label; fi
    done
    echo
    [[ -z $settings ]] || echo "Sign in to $settings from $name's Settings → Providers in T3."
    ((${#commands[@]} == 0)) || printf '%s\n' "${commands[@]}"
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
      sign_in "$agent"
      case $state in
        authenticated) echo "ok    $label is signed in$seen" ;;
        unauthenticated) echo "info  $label isn't signed in$seen  ->  $how" ;;
        *) echo "info  Couldn't tell whether $label is signed in  ->  $how" ;;
      esac
    done
    ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac
