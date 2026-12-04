#!/usr/bin/env bash
# Sets up the t3-sandbox WSL distro as root, for install.ps1: wsl.conf, the
# eth0 MTU, the apt repo and package, the agent user and its t3-sandbox
# config. Safe to re-run; a re-run also upgrades the package.
#
# Usage: distro-setup.sh COMPUTER   (Windows' computer name, lower case)
# Exits 100 while a wsl.conf change waits for a distro restart, so
# install.ps1 restarts it.
set -euo pipefail

computer=${1:?usage: distro-setup.sh COMPUTER}
export DEBIAN_FRONTEND=noninteractive

# shellcheck source=/dev/null # the distro's
. /etc/os-release
# incus-base, which the package depends on, is in Debian 13's main archive
# but not 12's.
if [[ $ID != debian || ${VERSION_ID%%.*} -lt 13 ]]; then
  echo "the t3-sandbox distro runs $PRETTY_NAME; it needs Debian 13 or later" >&2
  exit 1
fi

# systemd runs Incus and the MTU unit. Interop and automount off keep root in
# the distro away from Windows programs and C: (defence in depth: root here
# can turn them back on). agent is the default user, as `t3-sandbox` expects.
wsl_conf='[boot]
systemd=true
[interop]
enabled=false
appendWindowsPath=false
[automount]
enabled=false
mountFsTab=false
[user]
default=agent'
# The change waits for a restart while the distro's init is the one that saw
# it written: a restart starts a new PID 1. The marker records that init, so
# a run that fails later (say in apt) still gets its restart when retried.
# Written before wsl.conf, so no interruption leaves a change unmarked.
marker=/var/lib/t3-sandbox/wsl-conf-pending
init=$(cut -d ' ' -f 22 /proc/1/stat)
if [[ $(cat /etc/wsl.conf 2>/dev/null) != "$wsl_conf" ]]; then
  install -d /var/lib/t3-sandbox
  echo "$init" >"$marker"
  printf '%s\n' "$wsl_conf" >/etc/wsl.conf
fi

# WSL's eth0 has an MTU of 1280, too small for Tailscale's packets. tailscaled
# raises it when it runs in the distro, but here it runs in the sandbox, so
# nothing else would. 1340 is what Tailscale itself sets.
unit='[Unit]
Description=Raise eth0 MTU to 1340 for Tailscale inside the sandbox
After=network.target
[Service]
Type=oneshot
ExecStart=/usr/sbin/ip link set dev eth0 mtu 1340
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target'
if [[ $(cat /etc/systemd/system/t3-sandbox-mtu.service 2>/dev/null) != "$unit" ]]; then
  printf '%s\n' "$unit" >/etc/systemd/system/t3-sandbox-mtu.service
fi
# Enabling works without a running systemd; starting needs one, which a
# fresh distro gets only after install.ps1 restarts it.
systemctl enable --quiet t3-sandbox-mtu.service
if [[ -d /run/systemd/system ]]; then
  systemctl start t3-sandbox-mtu.service
fi

# The signed apt repo, as the README's Debian instructions set it up.
command -v curl >/dev/null || { apt-get update && apt-get install -y curl ca-certificates; }
url=https://abdulrahman-aj.github.io/t3-sandbox
install -d /etc/apt/keyrings
curl -fsSLo /etc/apt/keyrings/t3-sandbox.asc "$url/key.asc"
echo "deb [signed-by=/etc/apt/keyrings/t3-sandbox.asc] $url/deb ./" >/etc/apt/sources.list.d/t3-sandbox.list
apt-get update
# Brings sudo, git and gh too.
apt-get install -y t3-sandbox

# UID 1000 when it's free, so Debian's first-launch prompt (/usr/lib/wsl/oobe.sh)
# finds a user and skips asking for one.
if ! id agent >/dev/null 2>&1; then
  uid=()
  getent passwd 1000 >/dev/null || uid=(--uid 1000)
  useradd --create-home --shell /bin/bash "${uid[@]}" agent
fi
# up's host setup uses sudo, and nobody types a password into a WSL distro.
if [[ $(cat /etc/sudoers.d/agent 2>/dev/null) != 'agent ALL=(ALL) NOPASSWD:ALL' ]]; then
  echo 'agent ALL=(ALL) NOPASSWD:ALL' >/etc/sudoers.d/agent
  chmod 0440 /etc/sudoers.d/agent
fi

# Settings every later `t3-sandbox` command must see, not just the first up.
# The name differs from the Linux boot's default (<computer>-sandbox) because
# both boots usually share a computer name, and so a tailnet device name.
# Lines the user already has win.
config=/home/agent/.config/t3-sandbox/config
install -d -o agent -g agent /home/agent/.config /home/agent/.config/t3-sandbox
[[ -f $config ]] || install -m 644 -o agent -g agent /dev/null "$config"
# Adds NAME=value unless the file sets NAME. A last line without a newline
# would otherwise run into the added one.
add() {
  ! grep -Eq "^[[:space:]]*${1%%=*}=" "$config" || return 0
  [[ ! -s $config || -z $(tail -c 1 "$config") ]] || echo >>"$config"
  echo "$1" >>"$config"
}
add "T3_SANDBOX_NAME=$computer-win-sandbox"
# Older versions of this script added it; VMs are always on now, and every
# command would say the line is no longer needed.
sed -i '/^T3_SANDBOX_VMS=1$/d' "$config"

if [[ -f $marker && $(cat "$marker") == "$init" ]]; then
  exit 100
fi
rm -f "$marker"
