#!/usr/bin/env bash
# A staging directory or a missing user bus must keep install offline.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d)
trap 'rm -rf -- "$dir"' EXIT
mkdir -p "$dir/bin" "$dir/manager"
ln -s "$repo/test/fake-user-systemctl.sh" "$dir/bin/systemctl"
export PATH=$dir/bin:$PATH TEST_MANAGER=$dir/manager
fail() { echo "FAIL $*" >&2; exit 1; }

TEST_USER_BUS=up make --no-print-directory -s -C "$repo" install DESTDIR="$dir/stage" PREFIX=/usr
[[ -f $dir/stage/usr/lib/systemd/user/t3-sandbox-link.timer ]] || fail "staged package did not ship the timer"
[[ ! -e $TEST_MANAGER/timer-enabled && ! -e $TEST_MANAGER/timer-started ]] ||
  fail "staged install activated the timer"

TEST_USER_BUS=down make --no-print-directory -s -C "$repo" install DESTDIR= PREFIX="$dir/offline"
[[ -f $dir/offline/lib/systemd/user/t3-sandbox-link.timer ]] || fail "offline install did not ship the timer"
[[ ! -e $TEST_MANAGER/timer-enabled && ! -e $TEST_MANAGER/timer-started ]] ||
  fail "offline install activated the timer"

TEST_USER_BUS=up make --no-print-directory -s -C "$repo" install DESTDIR= PREFIX="$dir/live"
[[ -f $TEST_MANAGER/timer-enabled && -f $TEST_MANAGER/timer-started ]] ||
  fail "live install did not enable and start the timer"
