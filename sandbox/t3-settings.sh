#!/usr/bin/env bash
# Merge the settings the sandbox needs into T3's settings file, which T3
# reads live. Runs as the agent user, from provision-user.sh.
# Usage: t3-settings.sh [AGENT...]  (the agents installed, as in
# T3_SANDBOX_AGENTS)
set -euo pipefail

agents=("$@")

# Lets the user's other machines link this sandbox as an environment, so
# their agents can send work here, which is what the sandbox is for. T3 keeps
# it behind Settings → Labs → Linked environments and has no command for it,
# so it goes into T3's settings file, which T3 reads live. Linking only lets
# those machines in; the sandbox still can't reach them (tailnet policy).
# Every run, as `t3 up` resets LAN and Connect: T3 saves "off" by leaving the
# key out, so an unset key can't tell a user's choice from no choice.
#
# Also the providers for the agents installed here that T3 leaves off until
# enabled: OpenCode and Antigravity (DEFAULT_DISABLED_PROVIDER_DRIVERS in its
# packages/contracts/src/settings.ts). Otherwise doctor says OpenCode is
# signed in while T3 refuses to start it. Antigravity runs the agy that mise
# installs, not one T3 picks by itself. Merged into what T3 wrote, such as
# Antigravity's sign-in method; Claude and Codex are on by default, so their
# entries (Codex's setupMode) are left as T3 wrote them.
enable=()
for agent in "${agents[@]}"; do
  case $agent in
    opencode) enable+=(opencode) ;;
    agy) enable+=(antigravity) ;;
  esac
done
settings=~/.t3/userdata/settings.json
mkdir -p "${settings%/*}"
# 0600, as T3 creates it.
[[ -e $settings ]] || (umask 077 && : >"$settings")
# As T3 writes it: a new file beside the one a link points to, with its mode,
# then renamed, so a full disk leaves the old file whole. An empty file reads
# as {}; anything but one JSON object stops here rather than being replaced.
real=$(readlink -f "$settings")
new=$(jq -s --arg agy ~/.local/share/mise/shims/agy 'if length == 0 then {}
  elif length == 1 and (.[0] | type) == "object" then .[0]
  else error("not one JSON object") end | .linkedEnvironmentsEnabled = true
  | reduce $ARGS.positional[] as $id (.; .providerInstances[$id] |= ({driver: $id} + (. // {}) + {enabled: true}
      | if $id == "antigravity" then .config.binaryPath = $agy else . end))' --args "${enable[@]}" <"$real")
tmp=$(mktemp -p "${real%/*}")
# The mode after the write, so a read-only file can still be replaced.
{ printf '%s\n' "$new" >"$tmp" && chmod --reference="$real" "$tmp" && mv "$tmp" "$real"; } ||
  { rm -f "$tmp"; exit 1; }
