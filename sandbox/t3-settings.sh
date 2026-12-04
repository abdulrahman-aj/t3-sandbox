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
# Also the providers of the agents t3-sandbox manages, each on exactly when
# its agent is installed here. T3 leaves OpenCode and Antigravity off until
# enabled (DEFAULT_DISABLED_PROVIDER_DRIVERS in its
# packages/contracts/src/settings.ts), so doctor would say OpenCode is signed
# in while T3 refused to start it. Provisioning removes the CLI of an agent
# dropped from T3_SANDBOX_AGENTS, so its provider goes off rather than
# offering threads that can't start. Antigravity runs the agy that mise
# installs, not one T3 picks by itself. Merged into what T3 wrote, such as
# Codex's setupMode and Antigravity's sign-in method, except a config.enabled,
# which T3 also honours when false (resolveProviderInstanceEnabled): dropped,
# so the top-level enabled is the one switch. Other providers are left as
# they are.
enable=()
for agent in "${agents[@]}"; do
  case $agent in
    claude) enable+=(claudeAgent) ;;
    codex | opencode) enable+=("$agent") ;;
    agy) enable+=(antigravity) ;;
  esac
done
settings=~/.t3/userdata/settings.json
mkdir -p "${settings%/*}"
# 0600, as T3 creates it.
[[ -e $settings ]] || (umask 077 && : >"$settings")
# T3 reloads on file changes and rereads before each save. A save that
# lands between our read and rename can be lost. We accept that window
# because stopping T3 would interrupt running agent turns.
# https://github.com/pingdotgg/t3code/blob/v0.1.13/apps/server/src/serverSettings.ts#L1413-L1416
# https://github.com/pingdotgg/t3code/blob/v0.1.13/apps/server/src/serverSettings.ts#L1228-L1235
#
# As T3 writes it: a new file beside the one a link points to, with its mode,
# then renamed, so a full disk leaves the old file whole. An empty file reads
# as {}; anything but one JSON object stops here rather than being replaced.
real=$(readlink -f "$settings")
new=$(jq -s --arg agy ~/.local/share/mise/shims/agy 'if length == 0 then {}
  elif length == 1 and (.[0] | type) == "object" then .[0]
  else error("not one JSON object") end | .linkedEnvironmentsEnabled = true
  | $ARGS.positional as $on
  | reduce ("claudeAgent", "codex", "opencode", "antigravity") as $id (.;
      .providerInstances[$id] |= ({driver: $id} + (. // {}) + {enabled: ($on | index($id) != null)} | del(.config.enabled)
        | if $id == "antigravity" and .enabled then .config.binaryPath = $agy else . end))' \
  --args "${enable[@]}" <"$real")
tmp=$(mktemp -p "${real%/*}")
# The mode after the write, so a read-only file can still be replaced.
{ printf '%s\n' "$new" >"$tmp" && chmod --reference="$real" "$tmp" && mv "$tmp" "$real"; } ||
  { rm -f "$tmp"; exit 1; }
