#!/usr/bin/env bash
# host/https-connects.sh counts only a direct TCP connection: not one to a
# proxy, and not a curl that measured nothing. Run by `make check`.
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
listener=
trap '[[ -n $listener ]] && kill "$listener"; rm -rf "$tmp"' EXIT

# A plain HTTP server: a TLS client still opens its TCP connection, and as a
# proxy it refuses to tunnel (CONNECT gets 501).
python3 -u -m http.server --bind 127.0.0.1 0 >"$tmp/server" 2>&1 &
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

((failed == 0)) && echo https-connects-ok
exit $failed
