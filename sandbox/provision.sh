#!/usr/bin/env bash
# System setup inside the sandbox. Runs as root; idempotent.
set -euo pipefail

user=agent
export DEBIAN_FRONTEND=noninteractive

# The image boots before its network is up; apt needs DNS.
timeout 60 sh -c 'until getent hosts archive.ubuntu.com >/dev/null; do sleep 1; done' ||
  { echo "no DNS in the sandbox after 60s" >&2; exit 1; }

apt-get update
# apparmor: on hosts that confine user namespaces with it (Ubuntu), T3's
# browser setup loads a profile for headless Chrome.
apt-get install -y --no-install-recommends \
  build-essential ca-certificates curl git gh jq python3 python3-venv \
  ripgrep stow sudo tmux unzip xz-utils docker.io docker-buildx apparmor

# Containers keep running when the nightly update restarts dockerd. Written
# only once, so agents' own daemon.json changes stay.
if [[ ! -e /etc/docker/daemon.json ]]; then
  echo '{"live-restore": true}' >/etc/docker/daemon.json
  systemctl reload docker
fi

if ! id "$user" >/dev/null 2>&1; then
  useradd --create-home --shell /bin/bash --groups sudo,docker "$user"
fi
# Full permission inside the sandbox so agents never stop to ask; the
# container is the boundary.
echo "$user ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/90-agent
chmod 0440 /etc/sudoers.d/90-agent
# Keeps the T3 user service running without an open login session.
loginctl enable-linger "$user"

if ! command -v tailscale >/dev/null; then
  curl -fsSL https://tailscale.com/install.sh | sh
fi

if [[ ! -e /nix/var/nix/profiles/default ]]; then
  curl -fsSL https://install.determinate.systems/nix | sh -s -- install --no-confirm
fi

# Keeps everything current without anyone running `t3-sandbox update`.
dir=$(dirname "$0")
install -m 0644 "$dir/t3-sandbox-update.service" "$dir/t3-sandbox-update.timer" /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now t3-sandbox-update.timer

# Tells every agent harness where it is (sandbox/AGENTS.md), through hooks
# that add to the user's own instructions (agent-config) instead of replacing
# them: system config for Claude, Codex and OpenCode here, and agy's rules
# folder in provision-user.sh.
install -D -m 0644 "$dir/AGENTS.md" /etc/t3-sandbox/AGENTS.md
install -d /etc/claude-code
ln -sfn /etc/t3-sandbox/AGENTS.md /etc/claude-code/CLAUDE.md
# A TOML literal string: the note has no ''' and needs no escaping.
install -d /etc/codex
{
  echo "# Written by t3-sandbox provisioning (sandbox/provision.sh)."
  echo "developer_instructions = '''"
  cat "$dir/AGENTS.md"
  echo "'''"
} >/etc/codex/config.toml
# OpenCode combines "instructions" from every config file. Merged, so system
# settings an agent put there survive; left alone if it isn't plain JSON.
oc=/etc/opencode/opencode.json
install -d /etc/opencode
[[ -e $oc ]] || echo '{}' >"$oc"
if jq --arg n /etc/t3-sandbox/AGENTS.md '.instructions = ((.instructions // []) - [$n] + [$n])' "$oc" >"$oc.tmp" 2>/dev/null; then
  mv "$oc.tmp" "$oc"
else
  rm -f "$oc.tmp"
  echo "skipped: $oc isn't plain JSON; add /etc/t3-sandbox/AGENTS.md to its instructions" >&2
fi
