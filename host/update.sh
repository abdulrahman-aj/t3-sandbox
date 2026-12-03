#!/usr/bin/env bash
# Update the sandbox now instead of waiting for the nightly run, then check
# the result. Takes no snapshot of its own: the rollback is the daily 03:00
# one, or run `t3-sandbox snapshot` first.
set -euo pipefail

name=${1:?usage: update.sh NAME AGENTS VERSION}
agents=${2:?usage: update.sh NAME AGENTS VERSION}
version=${3:?usage: update.sh NAME AGENTS VERSION}
repo=$(cd "$(dirname "$0")/.." && pwd)

# Through the nightly unit, so this can't run alongside a nightly run: if one
# is in progress, this waits for it instead.
if ! incus exec "$name" -- systemctl start t3-sandbox-update.service; then
  incus exec "$name" -- journalctl -u t3-sandbox-update -n 30 --no-pager
  exit 1
fi
bash "$repo/host/doctor.sh" "$name" "$agents" "$version"
