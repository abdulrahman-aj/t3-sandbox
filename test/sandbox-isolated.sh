#!/usr/bin/env bash
# Run by test/sandbox.sh as the agent user: the isolation smoke check
# (sandbox/isolated.sh) against a fake tailscale, since the test sandbox has
# no tailnet. It fails when an online device answers, and it can't pass when
# it can't read Tailscale's status or a probe fails locally.
set -uo pipefail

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
# One device at address $1, online or not ($2).
peer() { printf '{"Peer":{"k":{"HostName":"probe","Online":%s,"TailscaleIPs":["%s"]}}}' "$2" "$1"; }
status() {
  PATH=$bin:$PATH bash /usr/local/share/t3-sandbox/isolated.sh >/dev/null 2>&1
  echo $?
}

failed=0
expect() {
  local want=$1 got
  got=$(status)
  [[ $got == "$want" ]] || { echo "isolated.sh exited $got, not $want, for: $2" >&2; failed=1; }
}
fake ''
expect 2 "a failing tailscale"
# Loopback refuses at once, which counts as reaching it: a policy drops
# packets, so only a timeout passes.
fake "$(peer 127.0.0.1 true)"
expect 1 "an online device that refuses"
fake "$(peer 127.0.0.1 false)"
expect 0 "an offline device"
# A probe that fails locally (timeout's own error) can't tell.
fake "$(peer 127.0.0.1 true)"
printf '#!/bin/sh\nexit 125\n' >"$bin/timeout"
chmod +x "$bin/timeout"
expect 2 "a probe that fails locally"
((failed == 0)) && echo isolated-ok
exit $failed
