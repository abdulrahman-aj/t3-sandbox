#!/usr/bin/env bash
# Delete the sandbox, its snapshots and its profile. Asks first.
set -euo pipefail

name=${1:?usage: destroy.sh NAME}

if ! incus info "$name" >/dev/null 2>&1; then
  echo "$name doesn't exist"
  exit 0
fi
read -rp "Delete $name and all its snapshots? [y/N] " answer
[[ $answer == [yY] ]] || exit 1

# Log out first so the tailnet device isn't left signed in with a live key.
state=$(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }')
if [[ $state != RUNNING ]] || ! incus exec "$name" -- tailscale logout; then
  echo "warning: couldn't log $name out of Tailscale; remove it in the admin console" >&2
fi
incus delete --force "$name"
# The profile is shared by name; keep it if another instance still uses it.
incus profile delete t3-sandbox 2>/dev/null || true
