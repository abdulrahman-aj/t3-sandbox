#!/usr/bin/env bash
# Agent tooling inside the sandbox. Runs as the agent user; idempotent.
# Usage: provision-user.sh [AGENTS], separated by commas or spaces (default:
# all of them, as T3_SANDBOX_AGENTS in bin/t3-sandbox).
set -euo pipefail

dir=$(cd "$(dirname "$0")" && pwd)
all=(claude codex agy opencode)
IFS=', ' read -ra agents <<<"${1:-${all[*]}}"

if [[ ! -x ~/.local/bin/mise ]]; then
  curl -fsSL https://mise.run | sh
fi
# Login shells (~/.profile) and interactive ones (~/.bashrc) take PATH from
# path.sh. Last in each file, so it also drops the entries Ubuntu's
# ~/.profile adds again. mise shims rather than `mise activate`, so
# non-interactive shells (agent tool calls, the T3 service) find the CLIs
# too. Same approach as dotfiles.
# shellcheck disable=SC2016 # the line earlier versions wrote, literally
old='export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"'
if grep -qxF "$old" ~/.profile; then
  { grep -vxF "$old" ~/.profile || true; } >~/.profile.new
  mv ~/.profile.new ~/.profile
fi
for rc in ~/.profile ~/.bashrc; do
  grep -qxF ". $dir/path.sh" "$rc" || echo ". $dir/path.sh" >>"$rc"
done
# shellcheck disable=SC1091 # linted on its own
. "$dir/path.sh"

# The chosen agent CLIs, plus uv for Python projects and yq for YAML.
# mise's yq is mikefarah's jq-like one, not Ubuntu's Python wrapper of the
# same name. Agents can add more with `mise use -g`. Retried because mise
# checks some tools' signatures against Sigstore, whose TUF CDN sometimes
# fails a request; verification stays on, and a lasting failure still stops
# provisioning after the third try.
for try in 1 2 3; do
  mise use -g node@lts "${agents[@]}" uv yq && break
  ((try < 3)) || exit 1
  sleep 10
done
# An agent dropped from the list is removed too, so the sandbox has the ones
# you chose whether it's new or not. Only those in the config: unuse warns
# about the others.
configured=$(mise ls --global --json | jq -r 'keys[]')
for agent in "${all[@]}"; do
  if [[ " ${agents[*]} " != *" $agent "* ]] && grep -qx "$agent" <<<"$configured"; then
    mise unuse -g "$agent"
  fi
done

# Trusts project configs (mise.toml) under the agent's home, so a cloned
# repo's tools and env load without mise asking first. See TODO.md.
mise settings set trusted_config_paths "$HOME"

command -v t3 >/dev/null || npx -y t3@latest install

# Chrome libraries and sandbox permission for T3's built-in headless browser,
# which agents use for browser tasks. Needs root; HOME locates T3's runtime.
sudo --preserve-env=HOME ~/.local/bin/t3 browser setup

# T3's own background service, t3code.service. Installed here, not by
# connect.sh's `t3 up`: with T3 Connect and LAN access both off, `t3 up` keeps
# a service that exists but never installs one. A new service listens on
# 127.0.0.1 only (install writes T3CODE_LAN=false to ~/.t3/service.env), and
# `t3 update` repoints it at each new version, so the nightly update keeps it
# current. Only when none is installed: re-provisioning leaves a running
# service alone, and install would refuse one newer than this CLI. A
# standalone assignment, so a failed `t3 status` stops provisioning instead
# of reading as no service.
status=$(t3 status --json)
if jq -e '.service.installed == false' <<<"$status" >/dev/null; then
  t3 service install
fi

# Lets the user's other machines link this sandbox as an environment, so
# their agents can send work here, which is what the sandbox is for. T3 keeps
# it behind Settings → Labs → Linked environments and has no command for it,
# so it goes into T3's settings file, which T3 reads live. Linking only lets
# those machines in; the sandbox still can't reach them (tailnet policy).
# Every run, as `t3 up` resets LAN and Connect: T3 saves "off" by leaving the
# key out, so an unset key can't tell a user's choice from no choice.
settings=~/.t3/userdata/settings.json
mkdir -p "${settings%/*}"
# 0600, as T3 creates it.
[[ -e $settings ]] || (umask 077 && : >"$settings")
# As T3 writes it: a new file beside the one a link points to, with its mode,
# then renamed, so a full disk leaves the old file whole. An empty file reads
# as {}; anything but one JSON object stops here rather than being replaced.
real=$(readlink -f "$settings")
new=$(jq -s 'if length == 0 then {}
  elif length == 1 and (.[0] | type) == "object" then .[0]
  else error("not one JSON object") end | .linkedEnvironmentsEnabled = true' "$real")
tmp=$(mktemp -p "${real%/*}")
# The mode after the write, so a read-only file can still be replaced.
{ printf '%s\n' "$new" >"$tmp" && chmod --reference="$real" "$tmp" && mv "$tmp" "$real"; } ||
  { rm -f "$tmp"; exit 1; }

# The sandbox's skills, in every harness (link-skills.sh says why).
bash "$dir/link-skills.sh"
