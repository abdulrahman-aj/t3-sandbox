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

# The on-demand desktop (desktop.sh): a user unit for the agent user, started
# only by the command, so it costs nothing until used.
install -m 0644 "$dir/t3-sandbox-desktop.service" /etc/systemd/user/
chmod 0755 "$dir/desktop.sh" "$dir/desktop-session.sh"
ln -sfn "$dir/desktop.sh" /usr/local/bin/t3-sandbox-desktop

# Notes for the agents, starting with how to use the desktop.
install -D -m 0644 "$dir/AGENTS.md" /etc/t3-sandbox/AGENTS.md
