#!/usr/bin/env bash
# Checks a sandbox from its host (the test VM in host-setup.sh): the agent
# toolbox and its config work, and every way into the sandbox gets the
# agent's PATH. Usage: test/sandbox.sh NAME
set -euo pipefail

name=${1:?usage: sandbox.sh NAME}
dir=$(dirname "$0")
incus file push "$dir/sandbox-toolbox.sh" "$dir/sandbox-path.sh" "$name/tmp/"
incus exec "$name" -- su - agent -c 'bash /tmp/sandbox-toolbox.sh'

# Each shell sources the check, so it reads that shell's own PATH. No SSH:
# the test sandbox has no Tailscale login.
uid=$(incus exec "$name" -- id -u agent)
check='. /tmp/sandbox-path.sh'
results=$(
  # `t3-sandbox shell`: an interactive login shell, which needs a terminal.
  incus exec "$name" -- script -qec 'su - agent' /dev/null <<<"$check shell; exit"
  incus exec "$name" -- su - agent -c "$check su-login"
  incus exec "$name" -- su agent -c "$check su"
  incus exec --user "$uid" "$name" -- bash -c "$check exec"
  incus exec --user "$uid" "$name" -- bash -ic "$check exec-interactive" 2>/dev/null
  incus exec "$name" -- su - agent -c "systemd-run --user --wait --pipe --quiet bash -c '$check user-service'"
)
results=$(tr -d '\r' <<<"$results" | grep '^PATH-' || true)
echo "$results"
[[ $(grep -c '^PATH-OK ' <<<"$results") == 6 ]]
