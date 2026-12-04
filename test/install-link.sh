#!/usr/bin/env bash
# A staging directory or a missing user bus must keep install offline.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
mkdir "$dir/bin"
ln -s "$repo/test/fake-user-systemctl.sh" "$dir/bin/systemctl"
export PATH=$dir/bin:$PATH TEST_ACTIVATED=$dir/activated
fail() { echo "FAIL $*" >&2; exit 1; }

TEST_USER_BUS=up make --no-print-directory -s -C "$repo" install DESTDIR="$dir/stage" PREFIX=/usr
[[ ! -e $TEST_ACTIVATED ]] || fail "staged install activated the timer"

TEST_USER_BUS=down make --no-print-directory -s -C "$repo" install DESTDIR= PREFIX="$dir/offline"
[[ ! -e $TEST_ACTIVATED ]] || fail "offline install activated the timer"

units=$dir/offline/lib/systemd/user
[[ -f $units/t3-sandbox-link.timer ]] || fail "offline install did not ship the timer"
# Resolve the script the installed service passes to Bash.
script=$(sed -n 's/^ExecStart=[^ ]* //p' "$units/t3-sandbox-link.service")
script=${script#\"}
script=${script%\"}
if [[ $script != "$dir/offline/"* || ! -f $script ]] || ! bash -n "$script"; then
  fail "the installed service does not run a script under its prefix"
fi

TEST_USER_BUS=up make --no-print-directory -s -C "$repo" install DESTDIR= PREFIX="$dir/live"
[[ -e $TEST_ACTIVATED ]] || fail "live install did not try activation"
