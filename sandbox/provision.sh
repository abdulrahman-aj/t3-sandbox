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

# Configure retries and pick the fastest healthy Ubuntu mirror before any apt
# call (including Tailscale, T3's browser setup, desktop and agent installs).
bash "$dir/apt.sh" configure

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
bash "$dir/apt.sh" install --if-missing --no-install-recommends -- "${packages[@]}"

# Every user's clones fetch LFS files instead of leaving pointer files.
git lfs install --system

# Containers keep running when the nightly update restarts dockerd. Written
# only once, so agents' own daemon.json changes stay.
if [[ ! -e /etc/docker/daemon.json ]]; then
  echo '{"live-restore": true}' >/etc/docker/daemon.json
  systemctl reload docker
fi

# On boot, the sandbox's udev rules can give the VM devices and GPU render
# nodes to kvm and render respectively, with no access for other users.
device_groups=(kvm)
for node in /dev/dri/renderD*; do
  [[ -c $node ]] || continue
  getent group render >/dev/null || groupadd --system render
  device_groups+=(render)
  break
done
device_group_list=$(IFS=,; echo "${device_groups[*]}")
if ! id "$user" >/dev/null 2>&1; then
  useradd --create-home --shell /bin/bash --groups "sudo,docker,$device_group_list" "$user"
else
  groups=" $(id -nG "$user") "
  for group in "${device_groups[@]}"; do
    [[ $groups == *" $group "* ]] || usermod -aG "$group" "$user"
  done
fi
# Full permission inside the sandbox so agents never stop to ask; the
# container is the boundary. sudo keeps Ubuntu's secure_path: the agent's
# tools are per-user (mise picks versions from HOME, which sudo sets to
# /root), so root's PATH couldn't run them anyway.
echo "$user ALL=(ALL) NOPASSWD:ALL" >/etc/sudoers.d/90-agent
chmod 0440 /etc/sudoers.d/90-agent

# The systemd user manager, and so T3 and every user unit, gets its PATH and
# T3_SANDBOX from path.sh. Installed before the manager first starts; a
# running one rereads generators on daemon-reload.
chmod 0755 "$dir/path-env-generator.sh"
install -d /etc/systemd/user-environment-generators
ln -sfn "$dir/path-env-generator.sh" /etc/systemd/user-environment-generators/90-t3-sandbox-path
# Keeps the T3 user service running without an open login session.
loginctl enable-linger "$user"
# An interrupted upgrade can leave the group in /etc/group while the running
# manager still has its old groups. Check the manager before restarting T3.
unit=user@$(id -u "$user").service
pid=$(systemctl show --property MainPID --value "$unit")
if ((pid)); then
  gids=$(getent group "${device_groups[@]}" | cut -d: -f3)
  if ! awk -v gids="$gids" '
    BEGIN { split(gids, ids); for (i in ids) missing[ids[i]] = 1 }
    $1 == "Groups:" { for (i = 2; i <= NF; i++) delete missing[$i] }
    END { exit (length(missing) != 0) }' "/proc/$pid/status"; then
    systemctl restart "$unit"
  fi
else
  systemctl start "$unit"
fi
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

# Tells every agent harness where it is (sandbox/AGENTS.md), through system
# config that adds to the user's own instructions (agent-config) instead of
# replacing them; link-skills.sh explains why agy gets the rules from a skill
# instead. Keep the note to the core rules and a pointer to the t3-sandbox
# skill: it's in every prompt, and the how-tos belong in the skill
# (sandbox/skills/t3-sandbox). Every harness, not only T3_SANDBOX_AGENTS:
# each file is read only by its own agent, so the others cost nothing, and an
# agent added later (by `up` or by an agent with mise) finds its note there.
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
# OpenCode combines "instructions" from every config file and reads comments
# in .json. Owned by provisioning like the files above; the note says so.
install -d /etc/opencode
cat >/etc/opencode/opencode.json <<'EOF'
// Written by t3-sandbox provisioning (sandbox/provision.sh).
{"instructions": ["/etc/t3-sandbox/AGENTS.md"]}
EOF
