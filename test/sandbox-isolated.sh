#!/usr/bin/env bash
# The isolation smoke check (sandbox/isolated.sh) against a fake tailscale:
# it fails when an online device answers, it can't pass when it can't read
# Tailscale's status or a probe fails locally, and the mesh lets only other
# sandboxes' 443 through. Run by `make check`, and by test/sandbox.sh as the
# agent user inside the test sandbox, which has no tailnet.
# Usage: sandbox-isolated.sh [ISOLATED_SH]
set -uo pipefail

script=${1:-/usr/local/share/t3-sandbox/isolated.sh}
real_timeout=$(command -v timeout)
bin=$(mktemp -d)
trap 'rm -rf "$bin"' EXIT
# A tailscale whose `status --json` prints $1, or fails when $1 is empty.
fake() {
  if [[ -n $1 ]]; then
    printf '#!/bin/sh\ncat <<"EOF"\n%s\nEOF\n' "$1"
  else
    printf '#!/bin/sh\nexit 1\n'
  fi >"$bin/tailscale"
  chmod +x "$bin/tailscale"
}
# One device at address $1, online or not ($2), with tags $3 (a JSON array).
peer() { printf '{"Peer":{"k":{"HostName":"a probe","Online":%s,"TailscaleIPs":["%s"],"Tags":%s}}}' "$2" "$1" "${3:-[]}"; }
# A timeout that acts as if the policy dropped port $1 (the probe's last
# argument), and lets the rest through to loopback, which refuses at once.
drops() {
  # shellcheck disable=SC2016 # the fake's own variables
  printf '#!/bin/bash\n[ "${!#}" = %s ] && exit 124\nexec %q "$@"\n' "$1" "$real_timeout" >"$bin/timeout"
  chmod +x "$bin/timeout"
}

failed=0
expect() {
  local want=$1 what=$2 got
  shift 2
  PATH=$bin:$PATH bash "$script" "$@" >/dev/null 2>&1
  got=$?
  [[ $got == "$want" ]] || { echo "isolated.sh exited $got, not $want, for: $what" >&2; failed=1; }
}
fake ''
expect 2 "a failing tailscale"
# Loopback refuses at once, which counts as reaching it: a policy drops
# packets, so only a timeout passes.
fake "$(peer 127.0.0.1 true)"
expect 1 "an online device that refuses"
fake "$(peer 127.0.0.1 false)"
expect 0 "an offline device"

# The mesh: another sandbox's T3 on 443 is allowed, nothing else is.
sandbox=$(peer 127.0.0.1 true '["tag:t3-sandbox"]')
drops 22
fake "$sandbox"
expect 0 "another sandbox's 443, with the mesh" 1
expect 1 "another sandbox's 443, without the mesh"
expect 1 "another sandbox's 443, with the mesh set to something other than 1" yes
fake "$(peer 127.0.0.1 true)"
expect 1 "a device of yours on 443, with the mesh" 1
drops 0
fake "$sandbox"
expect 1 "another sandbox's SSH, with the mesh" 1

# A probe that fails locally (timeout's own error) can't tell.
fake "$(peer 127.0.0.1 true)"
printf '#!/bin/sh\nexit 125\n' >"$bin/timeout"
chmod +x "$bin/timeout"
expect 2 "a probe that fails locally"
((failed == 0)) && echo isolated-ok
exit $failed
