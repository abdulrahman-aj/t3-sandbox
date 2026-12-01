#!/usr/bin/env bash
# Create the sandbox container if missing, then (re)run provisioning.
# Re-running updates the profile and provisioning on an existing sandbox.
set -euo pipefail
# Nothing here reads input, but incus profile create and launch read YAML
# config from a non-terminal stdin, so an agent's open pipe would stall them.
exec </dev/null

name=${1:?usage: create.sh NAME IMAGE [MEMORY CPUS PRIORITY]}
image=${2:?usage: create.sh NAME IMAGE [MEMORY CPUS PRIORITY]}
repo=$(cd "$(dirname "$0")/.." && pwd)
settings=("${3-}" "${4-}" "${5-}")

incus profile show t3-sandbox >/dev/null 2>&1 || incus profile create t3-sandbox
limits() { bash "$repo/host/limits.sh" "$name" "${settings[@]}" sync; }
# Before the profile edit, so an invalid setting stops `up` before it changes
# anything, and a sandbox from 0.1.2, whose memory limit was on the profile,
# has it on the instance before the edit removes it.
if incus info "$name" >/dev/null 2>&1; then limits; fi
incus profile edit t3-sandbox <"$repo/host/profile.yaml"

if ! incus info "$name" >/dev/null 2>&1; then
  # Created stopped, so it starts with its limits.
  incus create "$image" "$name" --profile default --profile t3-sandbox
  limits
fi
# Re-provisioning a stopped sandbox needs it running.
# CSV status comes from the API untranslated; awk reads all input, so no SIGPIPE.
state=$(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }')
[[ $state == RUNNING ]] || incus start "$name"

dest=/usr/local/share/t3-sandbox
incus exec "$name" -- mkdir -p "$dest"
incus file push "$repo"/sandbox/* "$name$dest/"
# The host's timezone, so the nightly update runs at night for you. Links
# rather than timedatectl, which needs D-Bus: minimal hosts lack it, and a
# just-launched sandbox hasn't started it yet. systemd notices the change.
tz=$(readlink /etc/localtime | sed -n 's|.*/zoneinfo/||p' || true)
incus exec "$name" -- ln -sf "/usr/share/zoneinfo/${tz:-Etc/UTC}" /etc/localtime
incus exec "$name" -- bash "$dest/provision.sh"
incus exec "$name" -- su - agent -c "bash $dest/provision-user.sh"
