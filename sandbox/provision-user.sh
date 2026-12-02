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
# same name. Agents can add more with `mise use -g`.
mise use -g node@lts "${agents[@]}" uv yq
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

# The sandbox note (see provision.sh) for agy, which combines GEMINI.md with
# AGENTS.md in its home. Not its rules folder: T3 runs agy with a private home
# that links in only these two files from ~/.gemini. Left alone if something
# else, such as agent-config, put a GEMINI.md there.
note=/etc/t3-sandbox/AGENTS.md
gemini=~/.gemini/GEMINI.md
if [[ $(readlink "$gemini") == "$note" ]] || [[ ! -e $gemini && ! -L $gemini ]]; then
  mkdir -p ~/.gemini
  ln -sfn "$note" "$gemini"
else
  echo "left $gemini alone, so agy won't see $note" >&2
fi
