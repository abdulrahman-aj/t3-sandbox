#!/usr/bin/env bash
# sandbox/serve-t3.sh publishes T3 on 443 and takes the old desktop off it,
# and fails, for up to stop, whenever it can't tell that the desktop is off.
# Against a fake tailscale that keeps Serve's config in a file. Run by
# `make check`.
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
state=$tmp/serve.json
# Status fails while $tmp/status-fails exists, prints that file instead
# while $tmp/status-text does, and removing the path fails while
# $tmp/off-fails exists or when 443 has no such handler.
# shellcheck disable=SC2016 # jq programs
cat >"$tmp/bin/tailscale" <<EOF
#!/bin/sh
edit() { jq "\$@" "$state" >"$state.new" && mv "$state.new" "$state"; }
case "\$*" in
  "serve status --json")
    [ ! -e "$tmp/status-fails" ] || exit 1
    if [ -e "$tmp/status-text" ]; then cat "$tmp/status-text"; else cat "$state"; fi ;;
  "serve --bg --https=443 "*) edit --arg u "\$4" '.Web["box:443"].Handlers["/"].Proxy = \$u' ;;
  "serve --https=443 --set-path=/desktop off")
    [ ! -e "$tmp/off-fails" ] || exit 1
    jq -e '.Web["box:443"].Handlers | has("/desktop")' "$state" >/dev/null || exit 1
    edit 'del(.Web["box:443"].Handlers["/desktop"])' ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$tmp/bin/tailscale"
export PATH=$tmp/bin:$PATH
run() { bash "$repo/sandbox/serve-t3.sh" >/dev/null 2>&1; }
legacy() { echo '{"Web": {"box:443": {"Handlers": {"/desktop": {"Proxy": "http://127.0.0.1:6080"}}}}}' >"$state"; }
desktop_on_443() { jq -e '.Web["box:443"].Handlers | has("/desktop")' "$state" >/dev/null; }
t3_on_443() { jq -e '.Web["box:443"].Handlers["/"].Proxy == "http://127.0.0.1:3773"' "$state" >/dev/null; }

failed=0
fail() { echo "FAIL $*" >&2; failed=1; }

echo '{}' >"$state"
run || fail "a fresh sandbox failed"
t3_on_443 || fail "a fresh sandbox doesn't publish T3"

legacy
run || fail "a sandbox with the old desktop failed"
t3_on_443 || fail "a sandbox with the old desktop doesn't publish T3"
if desktop_on_443; then fail "the old desktop is still on 443"; fi

# A /desktop on another port is someone else's: kept, and up carries on.
echo '{"Web": {"box:9000": {"Handlers": {"/desktop": {"Proxy": "http://127.0.0.1:9001"}}}}}' >"$state"
run || fail "a /desktop on another port failed"
jq -e '.Web["box:9000"].Handlers | has("/desktop")' "$state" >/dev/null || fail "a /desktop on another port was removed"

# Each way of not knowing stops up.
legacy
touch "$tmp/status-fails"
if run; then fail "succeeded though Serve's status failed"; fi
rm "$tmp/status-fails"
echo 'not JSON' >"$tmp/status-text"
if run; then fail "succeeded though Serve's status wasn't JSON"; fi
rm "$tmp/status-text"
touch "$tmp/off-fails"
if run; then fail "succeeded though removing the old desktop failed"; fi

((failed == 0)) && echo serve-t3-ok
exit $failed
