#!/usr/bin/env bash
# host/tailnet-policy.sh treats the login, which comes from inside the
# sandbox, as text: hostile logins neither run commands nor change the
# lines around the policy tests. Run by `make check`.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
doc=$repo/host/tailnet-policy.md
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failed=0
fail() { echo "FAIL $*" >&2; failed=1; }
check() {
  local login=$1 want=$2 out
  out=$(bash "$repo/host/tailnet-policy.sh" "$login") || { fail "exited non-zero for: $login"; return; }
  # Every line keeps its place, and only the test lines change.
  diff <(grep -v '"proto"' "$doc") <(grep -v '"proto"' <<<"$out") >/dev/null || fail "other lines changed for: $login"
  [[ $(wc -l <<<"$out") == $(wc -l <"$doc") ]] || fail "line count changed for: $login"
  grep '"proto"' <<<"$out" | grep -qF "$want" || fail "test lines lack $want for: $login"
}
check 'me@example.com' 'me@example.com'
# sed's whole-match, delimiter and escape characters.
check 'a&b/c\d@example.com' 'a&b/c\d@example.com'
# A newline is dropped rather than splitting the line.
check $'me@exa\nmple.com' 'me@example.com'
# GNU sed's e command, as it would arrive in a sed script.
check "x/;e touch $tmp/pwned;s/x/" "x/;e touch $tmp/pwned;s/x/"
[[ ! -e $tmp/pwned ]] || fail "a login ran a command"
# No login leaves the placeholder.
check '' 'YOUR_LOGIN'

((failed == 0)) && echo tailnet-policy-ok
exit $failed
