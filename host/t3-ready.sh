#!/usr/bin/env bash
# Exit 1 for an inbound reachability failure, 2 if T3 didn't answer.
set -uo pipefail

usage='usage: t3-ready.sh NAME URL up|doctor [FIX_PREFIX]'
name=${1:?$usage}
url=${2:?$usage}
mode=${3:?$usage}
dir=$(dirname "$0")
fail() {
  if [[ $mode == doctor ]]; then
    echo "FAIL  $1  ->  $2"
  else
    echo "$1" >&2
  fi
}
# Use the same path a linked T3 takes. Serve answers 502 while T3 is
# starting, as it is right after up or an update restarts it.
fetch=(curl --disable --noproxy '*' -fsS -o /dev/null --max-time 5
  --retry 30 --retry-delay 1 --retry-all-errors --retry-max-time 60 "$url")
# The outbound smoke check can't see the inbound rule. Only a host on the
# tailnet can test it. Under WSL, Windows can be on the tailnet while this
# host has no route to the sandbox.
if timeout 5 tailscale status >/dev/null 2>&1; then
  if "${fetch[@]}" 2>/dev/null; then
    [[ $mode != doctor ]] || echo "ok    This host can reach $url over the tailnet"
    exit 0
  fi
  status=0
  bash "$dir/https-connects.sh" "$url" || status=$?
  if ((status == 1)); then
    fail "$(bash "$dir/tailnet-inbound.sh" "$url")" "see $dir/tailnet-policy.md"
    exit 1
  fi
else
  if [[ $mode == doctor ]]; then
    echo "info  This host isn't on the tailnet, so doctor couldn't check that your devices reach $url"
  else
    echo "Couldn't check $url from this host. If it doesn't open on your devices, see $dir/tailnet-policy.md." >&2
  fi
  if timeout 70 incus exec "$name" -- su - agent -c "$(printf '%q ' "${fetch[@]}")" </dev/null >/dev/null 2>&1; then
    [[ $mode != doctor ]] || echo "ok    T3 answers at $url from inside $name"
    exit 0
  fi
fi
fail "T3 didn't answer at $url" "${4:-}t3-sandbox up"
exit 2
