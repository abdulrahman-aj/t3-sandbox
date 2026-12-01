#!/usr/bin/env bash
# System setup inside the sandbox. Runs as root; idempotent.
set -euo pipefail

user=agent
dir=$(cd "$(dirname "$0")" && pwd)
export DEBIAN_FRONTEND=noninteractive

# Agents run `sudo apt install` themselves, and sudo drops DEBIAN_FRONTEND,
# so debconf is noninteractive for everyone: a package's question would
# otherwise wait for an answer in a terminal nobody watches.
echo 'debconf debconf/frontend select Noninteractive' | debconf-set-selections

# The image boots before its network is up; apt needs DNS.
timeout 60 sh -c 'until getent hosts archive.ubuntu.com >/dev/null; do sleep 1; done' ||
  { echo "no DNS in the sandbox after 60s" >&2; exit 1; }

apt-get update
# Each listed even if the image has it today, so a new image or
# `apt autoremove` can't drop it.
packages=(
  # Building and fetching code.
  build-essential ca-certificates curl git gh jq python3 python3-venv ripgrep stow sudo tmux unzip xz-utils
  # apparmor: on hosts that confine user namespaces with it (Ubuntu), T3's
  # browser setup loads a profile for headless Chrome.
  docker.io docker-buildx docker-compose-v2 apparmor
  # Files, archives, databases, PDFs and large files in Git, which agents
  # meet in repos and downloads.
  file gawk zstd zip rsync sqlite3 poppler-utils git-lfs
  # Debugging processes.
  lsof strace psmisc
  # Downloading and checking signatures.
  wget gnupg
  # The sandbox agent CLIs run their sandboxed commands in on Linux.
  bubblewrap
  # Base-image tools agents already rely on: pagers, networking, processes,
  # SSH, patches, hex dumps, time zones and TLS.
  less netcat-openbsd iproute2 iputils-ping procps openssh-client patch xxd tzdata openssl
)
apt-get install -y --no-install-recommends "${packages[@]}"

# Every user's clones fetch LFS files instead of leaving pointer files.
git lfs install --system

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
# container is the boundary. sudo keeps Ubuntu's secure_path: the agent's
# tools are per-user (mise picks versions from HOME, which sudo sets to
# /root), so root's PATH couldn't run them anyway.
echo "$user ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/90-agent
chmod 0440 /etc/sudoers.d/90-agent

# The systemd user manager, and so T3 and every user unit, gets its PATH from
# path.sh. Installed before the manager first starts; a running one rereads
# generators on daemon-reload.
chmod 0755 "$dir/path-env-generator.sh"
install -d /etc/systemd/user-environment-generators
ln -sfn "$dir/path-env-generator.sh" /etc/systemd/user-environment-generators/90-t3-sandbox-path
# Keeps the T3 user service running without an open login session.
loginctl enable-linger "$user"
systemctl start "user@$(id -u "$user").service"
systemctl --user --machine="$user@" daemon-reload

if ! command -v tailscale >/dev/null; then
  curl -fsSL https://tailscale.com/install.sh | sh
fi

if [[ ! -e /nix/var/nix/profiles/default ]]; then
  curl -fsSL https://install.determinate.systems/nix | sh -s -- install --no-confirm
fi
# Lets the agent use the binary caches that flakes declare (after accepting
# the flake's config) instead of building from source. A trusted user can act
# as root through the Nix daemon, which the agent can already do through sudo.
# nix.custom.conf is the file Determinate Nix leaves to us.
if ! grep -qxF "trusted-users = root $user" /etc/nix/nix.custom.conf 2>/dev/null; then
  echo "trusted-users = root $user" >>/etc/nix/nix.custom.conf
  systemctl restart nix-daemon.service
fi

# Keeps everything current without anyone running `t3-sandbox update`.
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
