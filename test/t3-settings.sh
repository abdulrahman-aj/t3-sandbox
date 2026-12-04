#!/usr/bin/env bash
# sandbox/t3-settings.sh turns on linked environments and the providers T3
# leaves off for the agents installed, keeps every key T3 wrote, and leaves
# a file it can't read as JSON alone. Run by `make check`.
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp
file=$HOME/.t3/userdata/settings.json
run() { bash "$repo/sandbox/t3-settings.sh" "$@" 2>/dev/null; }

failed=0
# Fails, naming $1, unless jq's arguments after it (the expression last) hold
# for the settings file.
holds() {
  local what=$1
  shift
  jq -e "$@" "$file" >/dev/null || { echo "FAIL $what: $(cat "$file")" >&2; failed=1; }
}

# A new file: private, as T3 creates it.
run claude codex agy opencode
holds "a new file" '.linkedEnvironmentsEnabled and .providerInstances.opencode.enabled and
  .providerInstances.antigravity.enabled'
[[ $(stat -c %a "$file") == 600 ]] || { echo "FAIL a new file has mode $(stat -c %a "$file")" >&2; failed=1; }

# What T3 wrote stays: Codex's setup mode, Antigravity's sign-in method, a
# disabled Claude and other settings. The providers turned on get T3's driver
# and Antigravity the agy that mise installs.
cat >"$file" <<'EOF'
{"theme": "dark",
 "providerInstances": {
   "codex": {"driver": "codex", "config": {"setupMode": "managed"}},
   "claudeAgent": {"driver": "claudeAgent", "enabled": false},
   "antigravity": {"driver": "antigravity", "config": {"authMethod": "oauth-personal"}}}}
EOF
run claude codex agy opencode
# shellcheck disable=SC2016 # a jq variable
holds "T3's keys" --arg agy "$HOME/.local/share/mise/shims/agy" '.theme == "dark" and .linkedEnvironmentsEnabled and
  .providerInstances.codex == {driver: "codex", config: {setupMode: "managed"}} and
  .providerInstances.claudeAgent.enabled == false and
  .providerInstances.antigravity == {driver: "antigravity", enabled: true,
    config: {authMethod: "oauth-personal", binaryPath: $agy}} and
  .providerInstances.opencode == {driver: "opencode", enabled: true}'

# Only the agents installed.
echo '{}' >"$file"
run claude codex
holds "agents not installed" '.linkedEnvironmentsEnabled and (has("providerInstances") | not)'

# Through a link, as agent-config may make it: the target changes, the link stays.
mv "$file" "$tmp/target.json"
ln -s "$tmp/target.json" "$file"
run opencode
[[ -L $file ]] || { echo "FAIL the link was replaced" >&2; failed=1; }
holds "a linked file" '.providerInstances.opencode.enabled'

# Not one JSON object: an error, and the file stays as it was.
printf '[1]\n' >"$tmp/target.json"
if run opencode; then echo "FAIL accepted a file that isn't one JSON object" >&2; failed=1; fi
[[ $(cat "$tmp/target.json") == '[1]' ]] || { echo "FAIL changed a file that isn't one JSON object" >&2; failed=1; }

((failed == 0)) && echo t3-settings-ok
exit $failed
