#!/usr/bin/env bash
# Create the sandbox container if missing, then (re)run provisioning.
# Re-running updates the profile and provisioning on an existing sandbox.
set -euo pipefail

name=${1:?usage: create.sh NAME IMAGE}
image=${2:?usage: create.sh NAME IMAGE}
repo=$(cd "$(dirname "$0")/.." && pwd)

incus profile show t3-sandbox >/dev/null 2>&1 || incus profile create t3-sandbox
incus profile edit t3-sandbox <"$repo/host/profile.yaml"

if ! incus info "$name" >/dev/null 2>&1; then
  incus launch "$image" "$name" --profile default --profile t3-sandbox
fi
# Re-provisioning a stopped sandbox needs it running.
# CSV status comes from the API untranslated; awk reads all input, so no SIGPIPE.
state=$(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }')
[[ $state == RUNNING ]] || incus start "$name"

dest=/usr/local/share/t3-sandbox
incus exec "$name" -- mkdir -p "$dest"
incus file push "$repo"/sandbox/* "$name$dest/"
# The host's timezone, so the nightly update runs at night for you.
incus exec "$name" -- timedatectl set-timezone "$(timedatectl show --property Timezone --value)"
incus exec "$name" -- bash "$dest/provision.sh"
incus exec "$name" -- su - agent -c "bash $dest/provision-user.sh"
