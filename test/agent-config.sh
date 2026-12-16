#!/usr/bin/env bash
# sandbox/agent-config.sh keeps a clean clone current and installed, retries
# an install that failed without a new commit, and leaves a clone that's
# ahead, dirty, on another branch or of another repo alone, saying so for
# doctor, and never fails up. Against a local origin and a fake gh. Run by
# `make check`.
set -uo pipefail
unset T3_SANDBOX

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp/home GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$tmp/gitconfig
mkdir -p "$HOME" "$tmp/bin"
git config --global user.name test
git config --global user.email test@example.com
git config --global init.defaultBranch main

# The user's repo, whose install counts its runs and fails while $HOME/fail
# exists.
origin=$tmp/origin
git init -q "$origin"
# shellcheck disable=SC2016 # make's variables
printf 'install:\n\ttest "$(T3_SANDBOX)" = 1\n\ttest ! -e $(HOME)/fail\n\techo x >>$(HOME)/installs\n' >"$origin/Makefile"
git -C "$origin" add Makefile && git -C "$origin" commit -qm init
# gh clones from the local origin and names whichever repo $tmp/name holds,
# and fails, as when GitHub is down, while $tmp/gh-down exists.
echo me/agent-config >"$tmp/name"
cat >"$tmp/bin/gh" <<EOF
#!/bin/sh
[ ! -e "$tmp/gh-down" ] || exit 69
case "\$1 \$2" in
  "repo clone") exec git clone -q "$origin" "\$4" ;;
  "repo view") cat "$tmp/name" ;;
esac
EOF
chmod +x "$tmp/bin/gh"
export PATH=$tmp/bin:$PATH

clone=$HOME/agent-config
status=$HOME/.local/state/t3-sandbox/agent-config-status
run() { bash "$repo/sandbox/agent-config.sh" "$@" >/dev/null 2>&1; }
installs() { wc -l <"$HOME/installs" 2>/dev/null || echo 0; }
upstream() { echo "$1" >>"$origin/file" && git -C "$origin" add file && git -C "$origin" commit -qm "$1"; }
current() { [[ $(git -C "$clone" rev-parse HEAD) == "$(git -C "$origin" rev-parse HEAD)" ]]; }

failed=0
fail() { echo "FAIL $*" >&2; failed=1; }
# $1: what's checked; $2: installs expected; $3: whether doctor gets a reason.
expect() {
  [[ $(installs) == "$2" ]] || fail "$1: $(installs) installs, not $2"
  if [[ $3 == reason ]]; then
    [[ -s $status ]] || fail "$1: no reason for doctor"
  else
    [[ ! -e $status ]] || fail "$1: doctor got a reason: $(cat "$status")"
  fi
}

run up me/agent-config || fail "the first up failed"
expect "the first up" 1 none
run up me/agent-config
expect "an up with nothing new" 1 none

upstream one
run nightly
expect "a nightly run after a new commit" 2 none
current || fail "the nightly run didn't fast-forward"

# Interrupted: a failed install is retried without a new commit.
touch "$HOME/fail"
upstream two
run nightly || fail "a failed install failed the nightly run"
expect "a failed install" 2 reason
rm "$HOME/fail"
run nightly
expect "the retry after a failed install" 3 none

# Ahead: a local commit is kept, and nothing is installed, also when
# there's nothing new upstream, which fast-forwards as a no-op.
echo mine >"$clone/mine" && git -C "$clone" add mine && git -C "$clone" commit -qm mine
run nightly
expect "a clone with a local commit" 3 reason
upstream three
run nightly
expect "a clone with a local commit, behind too" 3 reason
[[ -e $clone/mine ]] || fail "the local commit is gone"
git -C "$clone" reset -q --hard origin/main
run nightly
expect "the clone back on main" 4 none
current || fail "the clone isn't current after the reset"

# Dirty: changes to tracked files are kept.
echo edit >>"$clone/file"
run nightly
expect "a clone with uncommitted changes" 4 reason
upstream four
run nightly
expect "a clone with uncommitted changes, behind too" 4 reason
grep -qx edit "$clone/file" || fail "the uncommitted change is gone"
git -C "$clone" checkout -q -- file
# Untracked files don't count.
touch "$clone/untracked"
run nightly
expect "a clone with an untracked file" 5 none

# Another branch.
git -C "$clone" checkout -qb topic
upstream five
run nightly
expect "a clone on another branch" 5 reason
[[ $(git -C "$clone" branch --show-current) == topic ]] || fail "the branch changed"
git -C "$clone" checkout -q main
run up me/agent-config
expect "up on main again" 6 none

# An empty setting turns the nightly refresh off.
run up ''
upstream six
run nightly
expect "a nightly run with the setting off" 6 none

run up me/agent-config
expect "up with the setting back" 7 none

# A clone of another repo is never installed, at night or by up, and doesn't
# stop up.
echo someone/else >"$tmp/name"
upstream seven
run nightly || fail "a clone of another repo failed the nightly run"
expect "a nightly run in a clone of another repo" 7 reason
run up me/agent-config || fail "a clone of another repo stopped up"
expect "up in a clone of another repo" 7 reason
echo me/agent-config >"$tmp/name"

# GitHub down: up carries on, without installing, and says why, also when it
# can't clone.
touch "$tmp/gh-down"
run up me/agent-config || fail "up stopped while GitHub was down"
expect "up while GitHub is down" 7 reason
rm -rf "$clone"
run up me/agent-config || fail "a failed clone stopped up"
expect "up with a failed clone" 7 reason
run nightly || fail "a missing clone failed the nightly run"
expect "a nightly run with no clone" 7 reason
rm "$tmp/gh-down"
run up me/agent-config
expect "up once GitHub is back" 8 none
current || fail "the new clone isn't current"

# State that can't be written, here a file where its directory goes: up
# still carries on.
rm -rf "$HOME/.local/state" && touch "$HOME/.local/state"
run up me/agent-config || fail "a state directory that can't be made stopped up"
rm "$HOME/.local/state"

((failed == 0)) && echo agent-config-ok
exit $failed
