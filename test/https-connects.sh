#!/usr/bin/env bash
# host/https-connects.sh counts only a direct TCP connection: not one to a
# proxy, and not a curl that measured nothing. Readiness also needs HTTP.
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
listener=
trap '[[ -n $listener ]] && kill "$listener"; rm -rf "$tmp"' EXIT

# A plain HTTP server: a TLS client still opens its TCP connection, and as a
# proxy it refuses to tunnel (CONNECT gets 501).
python3 "$repo/test/readiness-server.py" >"$tmp/server" 2>&1 &
listener=$!
for _ in $(seq 50); do
  port=$(grep -o 'port [0-9]*' "$tmp/server" | cut -d' ' -f2)
  [[ -n $port ]] && break
  sleep 0.1
done
[[ -n $port ]] || { echo "the test server didn't start" >&2; exit 1; }

failed=0
expect() {
  local want=$1 what=$2 got
  shift 2
  "$@" bash "$repo/host/https-connects.sh" "$url" >/dev/null 2>&1
  got=$?
  [[ $got == "$want" ]] || { echo "FAIL exited $got, not $want: $what" >&2; failed=1; }
}
url=https://127.0.0.1:$port/
expect 0 "a host that takes the connection" env
# Nothing listens on port 1, so only the proxy could make it look reachable.
url=https://127.0.0.1:1/
expect 1 "a host that refuses" env
# Without NO_PROXY, which could exempt 127.0.0.1 and hide a probe that uses
# the proxy.
expect 1 "a refusing host behind a proxy" env -u NO_PROXY -u no_proxy \
  HTTPS_PROXY="http://127.0.0.1:$port" https_proxy="http://127.0.0.1:$port"
mkdir "$tmp/bin" && printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/curl" && chmod +x "$tmp/bin/curl"
expect 2 "a curl that printed nothing" env PATH="$tmp/bin:$PATH"

# Force host-side probing without joining a tailnet; HTTP still crosses
# a real socket. The server answers 502 once, like Serve during startup.
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/tailscale"
chmod +x "$tmp/bin/tailscale"
export PATH=$tmp/bin:$PATH
rm "$tmp/bin/curl"
if ! timeout 10 bash "$repo/host/t3-ready.sh" test "http://127.0.0.1:$port/starting" up; then
  echo "FAIL readiness didn't recover when HTTP started working" >&2
  failed=1
fi
expect_unready() {
  local status=0
  timeout 75 bash "$repo/host/t3-ready.sh" test "$1" up || status=$?
  if ((status != 2)); then
    echo "FAIL readiness exited $status for $1, expected an HTTP failure" >&2
    return 1
  fi
}
# Both accept TCP. Run in parallel so they share the time spent retrying.
expect_unready "http://127.0.0.1:$port/unavailable" &
unavailable=$!
expect_unready "https://127.0.0.1:$port/" &
no_tls=$!
wait "$unavailable" || failed=1
wait "$no_tls" || failed=1

((failed == 0)) && echo https-connects-ok
exit $failed
