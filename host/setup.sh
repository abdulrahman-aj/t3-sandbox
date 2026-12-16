#!/usr/bin/env bash
# One-time host setup: install Incus, give it ID ranges for unprivileged
# containers, and initialise storage and networking. Supports Arch, Debian 13+,
# Ubuntu 26.04+ (older releases lack incus-base) and Fedora. Idempotent: safe to re-run.
# Run as root: sudo host/setup.sh USER POOL_SIZE
set -euo pipefail

user=${1:?usage: setup.sh USER POOL_SIZE}
pool_size=${2:?usage: setup.sh USER POOL_SIZE}
here=$(cd "$(dirname "$0")" && pwd)

# shellcheck source=/dev/null # the host's, not this repo's
. /etc/os-release
case " $ID ${ID_LIKE:-} " in
  *" arch "*)
    # Arch supports no partial upgrades: installing from a stale package list
    # can 404 or link against missing libraries. This also upgrades the
    # system, possibly the kernel (checked below). Skipped once installed, so
    # a repair doesn't upgrade the host.
    pacman -Q incus btrfs-progs >/dev/null 2>&1 || pacman -Syu --needed --noconfirm incus btrfs-progs
    ;;
  *" debian "* | *" ubuntu "*)
    # incus-base runs containers; the incus package adds VM support (QEMU and
    # its desktop libraries), which the sandbox doesn't use. Its recommended
    # dnsmasq-base gives the sandbox's network DHCP.
    dpkg -s incus-base btrfs-progs >/dev/null 2>&1 ||
      { apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y incus-base btrfs-progs; }
    ;;
  *" fedora "*)
    rpm -q incus btrfs-progs >/dev/null 2>&1 || dnf install -y incus btrfs-progs
    ;;
  *" nixos "*)
    echo "on NixOS, enable the flake's nixosModules.default and rebuild instead (see README)" >&2
    exit 1
    ;;
  *)
    echo "unsupported host distro: $ID (supported: Arch, Debian, Ubuntu, Fedora, NixOS)" >&2
    exit 1
    ;;
esac
# An upgrade that replaced the running kernel's modules (Arch removes them)
# leaves Incus unable to load loop, btrfs or networking modules.
if [[ ! -d /usr/lib/modules/$(uname -r) ]]; then
  echo "the kernel was upgraded: reboot, then run t3-sandbox up again" >&2
  exit 1
fi

# Unprivileged containers map their root to this host ID range, so root in the
# sandbox owns nothing on the host.
# Some packages start Incus on install, before these exist, so it restarts if
# they changed.
idmap_changed=
for file in /etc/subuid /etc/subgid; do
  if ! grep -qx 'root:1000000:1000000000' "$file" 2>/dev/null; then
    echo 'root:1000000:1000000000' >>"$file"
    idmap_changed=1
  fi
done

# incus.service (not only the socket) so containers with boot.autostart come
# back after a host reboot.
systemctl enable --now incus.socket incus.service
[[ -z $idmap_changed ]] || systemctl restart incus.service
usermod -aG incus-admin "$user"

# btrfs for copy-on-write snapshots: each one costs only what changed after
# it. Incus formats a sparse file as btrfs; it grows as used, up to
# POOL_SIZE, so the sandbox and its snapshots can't fill the host's disk.
# Also on a btrfs host: a pool straight on its filesystem has no limit but a
# btrfs quota, which must be enabled for the whole filesystem and doesn't
# count data that only snapshots keep.
if ! incus storage show default >/dev/null 2>&1; then
  # On a btrfs host, mark the disks directory nocow before Incus creates the
  # loop image, so the host doesn't double-CoW writes the pool's own btrfs
  # already CoWs. Harmless on non-btrfs filesystems.
  [[ ! -d /var/lib/incus/disks ]] || chattr +C /var/lib/incus/disks 2>/dev/null || true
  incus storage create default btrfs size="$pool_size" </dev/null
fi
# Preseeding an initialised daemon would try to recreate the bridge. JSON so
# nix/module.nix can read it too; Incus parses it as YAML.
if ! incus network show incusbr0 >/dev/null 2>&1; then
  incus admin init --preseed <"$here/preseed.json"
fi
