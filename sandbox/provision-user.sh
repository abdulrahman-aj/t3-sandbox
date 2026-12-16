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
# same name. Agents can add more with `mise use -g`, and pin versions there.
# GitHub release downloads can crawl on some routes. Use npm for Codex
# and skip the release delay so new models are available the day they ship.
codex_tool=npm:@openai/codex
agent_tools=("${agents[@]/codex/$codex_tool}")
tools=(node "${agent_tools[@]}" uv yq)
config=$HOME/.config/mise/config.toml
# Only add missing tools so `mise use` leaves pins alone. Keep the keys
# separate from install specs because the npm scope itself contains an @.
configured=$(mise ls --global --json | jq -r 'keys[]')
new=()
for tool in "${tools[@]}"; do
  grep -Fxq "$tool" <<<"$configured" && continue
  case $tool in
    node) new+=(node@lts) ;;
    "$codex_tool") new+=("${codex_tool}[minimum_release_age=0s]@latest") ;;
    *) new+=("$tool") ;;
  esac
done
# Retried because mise checks some tools' signatures against Sigstore, whose
# TUF CDN sometimes fails a request; verification stays on, and a lasting
# failure still stops provisioning after the third try.
for try in 1 2 3; do
  ((${#new[@]} == 0)) || mise use --path "$config" "${new[@]}" && break
  ((try < 3)) || exit 1
  sleep 10
done
# The rest installed as mise.toml asks, and the agents updated as the
# nightly update does (update.sh), both keeping pins. doctor names `up` as
# the fix for an outdated agent, such as an OpenCode without the
# --standalone that sandbox/agents-told.sh uses. Not fatal: both need a
# registry for anything not installed yet, including a newer "latest", and
# one that can't be reached mustn't stop the rest of `up`. doctor reports
# an agent that's missing or stays too old.
{ mise install "${tools[@]}" && mise upgrade "${agent_tools[@]}"; } ||
  echo "Couldn't install or update the agent CLIs; the nightly update tries again." >&2
# Only drop agents from the sandbox's file. `unuse -g` also edits linked
# files in conf.d, which can change the user's checkout.
configured=$(mise config ls --json | jq -r --arg path "$config" '.[] | select(.path == $path) | .tools[]')
for tool in "${all[@]/codex/$codex_tool}"; do
  if [[ " ${agent_tools[*]} " != *" $tool "* ]] && grep -Fxq "$tool" <<<"$configured"; then
    mise unuse --path "$config" "$tool"
  fi
done

# Trusts project configs (mise.toml) under the agent's home, so a cloned
# repo's tools and env load without mise asking first. See TODO.md.
mise settings set trusted_config_paths "$HOME"

# OpenCode creates its database on first use and doesn't guard against two
# processes doing it at once: when two start together in a home without one
# (T3's provider and doctor's checks, say), one dies with "table ... already
# exists". So it's created here, alone, before T3 is installed and starts
# OpenCode. A no-op once the database exists; a failure shows OpenCode's
# error but doesn't stop provisioning, and doctor's check repeats it.
if [[ " ${agents[*]} " == *" opencode "* ]]; then
  opencode debug config --standalone >/dev/null || true
fi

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
# T3, and so its agents, get T3_SANDBOX from the user manager, which has it
# once provision.sh reloads it, but a T3 that was already running doesn't: so
# the first run after an upgrade restarts it, once. Read from T3's own
# process, whose environment its agents inherit, not the manager's. Not grep
# -q: pipefail would fail the pipeline if tr got SIGPIPE.
pid=$(systemctl --user show --property MainPID --value t3code.service)
if ((pid)) && ! tr '\0' '\n' <"/proc/$pid/environ" | grep -x T3_SANDBOX=1 >/dev/null; then
  systemctl --user restart t3code.service
fi

# T3 settings that the sandbox needs (t3-settings.sh says which).
bash "$dir/t3-settings.sh" "${agents[@]}"

# The sandbox's skills, in every harness (link-skills.sh says why).
bash "$dir/link-skills.sh"
