#!/usr/bin/env bash
# One-time host setup on Arch Linux: install Incus, give it ID ranges for
# unprivileged containers, and initialise storage and networking.
# Idempotent: safe to re-run. Run as root: sudo host/setup.sh USER
set -euo pipefail

user=${1:?usage: setup.sh USER}
here=$(cd "$(dirname "$0")" && pwd)

# The storage pool lives on the host's btrfs root (see preseed.yaml).
[[ $(findmnt -no FSTYPE --target /var/lib) == btrfs ]] || { echo "/var/lib must be on btrfs" >&2; exit 1; }

# Arch supports no partial upgrades: installing from a stale package list can
# 404 or link against missing libraries. This also upgrades the system; reboot
# afterwards if the kernel changed, or Incus can't load its modules. Skipped
# once installed, so re-running `make up` to repair doesn't upgrade the host.
pacman -Q incus btrfs-progs >/dev/null 2>&1 || pacman -Syu --needed --noconfirm incus btrfs-progs

# Unprivileged containers map their root to this host ID range, so root in the
# sandbox owns nothing on the host.
for file in /etc/subuid /etc/subgid; do
  grep -qx 'root:1000000:1000000000' "$file" || echo 'root:1000000:1000000000' >>"$file"
done

# incus.service (not only the socket) so containers with boot.autostart come
# back after a host reboot.
systemctl enable --now incus.socket incus.service
usermod -aG incus-admin "$user"

# Preseeding an initialised daemon would try to recreate the pool and bridge.
if ! incus storage show default >/dev/null 2>&1; then
  incus admin init --preseed <"$here/preseed.yaml"
fi
