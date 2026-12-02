#!/usr/bin/env bash
# Checks a sandbox from its host (the test VM in host-setup.sh): the agent
# toolbox and its config work, the isolation smoke check behaves, and every
# way into the sandbox gets the agent's PATH. Usage: test/sandbox.sh NAME
set -euo pipefail

name=${1:?usage: sandbox.sh NAME}
dir=$(dirname "$0")
incus file push "$dir/sandbox-toolbox.sh" "$dir/sandbox-path.sh" "$dir/sandbox-isolated.sh" "$name/tmp/"
incus exec "$name" -- su - agent -c 'bash /tmp/sandbox-toolbox.sh'
incus exec "$name" -- su - agent -c 'bash /tmp/sandbox-isolated.sh'

# Each shell sources the check, so it reads that shell's own PATH. No SSH:
# the sandbox runs no SSH server, and Tailscale SSH is off.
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
# -o: the terminal's output runs into the lines around it.
checked=$(grep -ao 'PATH-[A-Z]* [^\r]*' <<<"$results" || true)
echo "$checked"
[[ $(grep -c '^PATH-OK ' <<<"$checked") == 6 ]] || { cat -v <<<"$results"; exit 1; }
