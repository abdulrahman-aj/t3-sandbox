#!/usr/bin/env bash
# Test host setup on another distro: in a throwaway VM, install the package
# from `make packages` (on NixOS, nix/module.nix), run its host/setup.sh and
# host/create.sh, then check the sandbox they made. Covers what `t3-sandbox up`
# does before its Tailscale and sign-in steps, which need a person.
# Needs this host's Incus, about 8 GiB of free RAM and 15 GiB of disk.
# Usage: test/host-setup.sh IMAGE, such as images:debian/13. For Fedora, use
# images:fedora/45/cloud: the plain image doesn't grow its root to the disk.
set -euo pipefail

image=${1:?usage: host-setup.sh IMAGE}
repo=$(cd "$(dirname "$0")/.." && pwd)
vm=t3s-test-$(tr -c 'a-z0-9\n' - <<<"${image#*:}")
# A login shell: on NixOS, incus exec otherwise has no PATH or NIX_PATH.
in_vm() { incus exec "$vm" -- /bin/sh -lc '"$@"' sh "$@"; }

# Secure Boot off: some images (NixOS) refuse it.
incus launch "$image" "$vm" --vm -c limits.cpu=4 -c limits.memory=8GiB -c security.secureboot=false \
  -d root,size=30GiB
# KEEP=1 leaves the VM for debugging; delete it with `incus delete --force`.
[[ -n ${KEEP:-} ]] || trap 'incus delete --force "$vm"' EXIT

timeout 300 sh -c "until incus exec $vm -- /bin/sh -lc 'getent hosts github.com' >/dev/null 2>&1; do sleep 3; done"
# Boot services must finish first: Arch's pacman-init.service sets up the
# keyring that pacman checks packages with, and a half-built one fails them
# as "unknown trust". Degraded counts as booted.
in_vm timeout 300 systemctl is-system-running --wait || true
incus file push --recursive --create-dirs "$repo/Makefile" "$repo/bin" "$repo/completions" "$repo/host" "$repo/sandbox" "$repo/nix" \
  "$repo/test" "$repo/out/packages" "$vm/root/t3-sandbox/"
share=/usr/share/t3-sandbox

if [[ $image == *nixos* ]]; then
  # The image's channel is configured but not downloaded, and named
  # explicitly: incus exec's environment lacks NIX_PATH even in a login shell.
  in_vm nix-channel --update
  in_vm nixos-rebuild switch -I nixpkgs=/nix/var/nix/profiles/per-user/root/channels/nixos \
    -I nixos-config=/root/t3-sandbox/test/nixos-host.nix
  # Incus starts on its socket, and the preseed waits for it.
  in_vm systemctl start incus-preseed.service
  # shellcheck disable=SC2016 # expanded in the VM
  share=$(in_vm sh -c 'readlink -f "$(command -v t3-sandbox)"' | sed 's|/bin/[^/]*$|/share/t3-sandbox|')
else
  case $image in
    *debian* | *ubuntu*) in_vm sh -c 'apt-get update && apt-get install -y /root/t3-sandbox/packages/*.deb' ;;
    *fedora*) in_vm sh -c 'dnf install -y /root/t3-sandbox/packages/*.rpm' ;;
    *arch*)
      # The image's kernel.org mirrors stall at times; Arch's geo mirror first.
      # shellcheck disable=SC2016 # pacman's variables
      in_vm sh -c 'printf "Server = %s\n" "https://geo.mirror.pkgbuild.com/\$repo/os/\$arch" | cat - /etc/pacman.d/mirrorlist >/tmp/m && mv /tmp/m /etc/pacman.d/mirrorlist'
      in_vm sh -c 'pacman -Syu --noconfirm && pacman -U --noconfirm /root/t3-sandbox/packages/*.pkg.tar.zst' ;;
    *) echo "no package for $image" >&2; exit 1 ;;
  esac
  # Installing can upgrade the kernel (Arch), which needs the reboot that
  # setup.sh asks for.
  # shellcheck disable=SC2016 # expanded in the VM
  if ! in_vm sh -c '[ -d "/usr/lib/modules/$(uname -r)" ]'; then
    incus restart "$vm"
    timeout 300 sh -c "until incus exec $vm -- /bin/sh -lc 'getent hosts github.com' >/dev/null 2>&1; do sleep 3; done"
  fi
  # Twice: the second run must be a no-op that succeeds.
  in_vm bash "$share/host/setup.sh" root 20GiB
  in_vm bash "$share/host/setup.sh" root 20GiB
fi
in_vm bash "$share/host/create.sh" test-sandbox images:ubuntu/26.04

echo "== checks"
in_vm sh -c 'findmnt -no FSTYPE --target /var/lib; incus storage show default | grep -E "^driver|source|size"'
in_vm sh -c 'incus storage show default | grep -qx "driver: btrfs"'
# shellcheck disable=SC2016 # expanded by the sandbox's shell
in_vm incus exec test-sandbox -- su - agent -c \
  'for c in claude codex opencode agy t3 nix docker gh; do command -v $c >/dev/null || { echo "missing $c"; exit 1; }; done; docker run --rm hello-world >/dev/null && echo tools-ok'
# T3_SANDBOX_VMS: on and off twice each, since repeats must be no-ops. With
# -accel kvm, QEMU exits non-zero unless it can create and run a KVM guest
# (here just its firmware) as the agent user.
in_vm bash "$share/host/vms.sh" test-sandbox 1
in_vm bash "$share/host/vms.sh" test-sandbox 1
in_vm incus exec test-sandbox -- sh -c 'apt-get install -yq --no-install-recommends qemu-system-x86 >/dev/null'
in_vm incus exec test-sandbox -- su - agent -c \
  '(sleep 2; echo quit) | qemu-system-x86_64 -accel kvm -m 64 -display none -monitor stdio >/dev/null'
# shellcheck disable=SC2016 # expanded in the sandbox
in_vm incus exec test-sandbox -- su - agent -c 'for d in vsock vhost-vsock; do [ -c /dev/$d ] && exec 3<>/dev/$d || exit 1; done'
in_vm bash "$share/host/vms.sh" test-sandbox ''
in_vm bash "$share/host/vms.sh" test-sandbox ''
in_vm incus exec test-sandbox -- sh -c '[ ! -e /dev/kvm ] && [ ! -e /dev/vsock ] && [ ! -e /dev/vhost-vsock ]'
in_vm t3-sandbox version
# Limits apply live: the sandbox's init keeps its PID while its cgroup
# changes, and Incus brings them back after a restart.
limits() { in_vm env T3_SANDBOX_NAME=test-sandbox t3-sandbox limits "$@"; }
cg() { in_vm incus exec test-sandbox -- cat "/sys/fs/cgroup/$1"; }
# Polls: Incus applies a CPU count through its scheduler, after the change returns.
cpus_are() {
  for _ in $(seq 30); do
    [[ $(in_vm incus exec test-sandbox -- nproc) == "$1" ]] && return
    sleep 1
  done
  return 1
}
pid() { in_vm incus list test-sandbox --format csv --columns p; }
host_cpus=$(in_vm nproc)
# The defaults: 16 GiB, every CPU, and cpu.weight 1 (low priority).
[[ $(cg memory.max) == 17179869184 && $(cg cpu.weight) == 1 ]]
cpus_are "$host_cpus"
init=$(pid)
limits memory=4GiB cpus=2 priority=normal
[[ $(cg memory.max) == 4294967296 && $(cg cpu.weight) == 100 ]]
cpus_are 2
[[ $(pid) == "$init" ]]
for bad in memory=4 memory=lots cpus=0 "cpus=$((host_cpus + 1))" priority=high disk=1GiB; do
  if limits "$bad" 2>/dev/null; then echo "accepted $bad" >&2; exit 1; fi
done
# 2 GiB in tmpfs, which the kernel can't reclaim, so a 1 GiB limit is refused.
in_vm incus exec test-sandbox -- sh -c 'head -c 2G /dev/zero >/dev/shm/fill'
if limits memory=1GiB; then echo "accepted a limit below use" >&2; exit 1; fi
in_vm incus exec test-sandbox -- rm /dev/shm/fill
[[ $(cg memory.max) == 4294967296 && $(pid) == "$init" ]]
in_vm incus restart test-sandbox
[[ $(cg memory.max) == 4294967296 && $(cg cpu.weight) == 100 ]]
cpus_are 2
# reset drops the overrides and applies the settings as they are now.
in_vm env T3_SANDBOX_NAME=test-sandbox T3_SANDBOX_MEMORY=6GiB t3-sandbox limits reset
[[ $(cg memory.max) == 6442450944 && $(cg cpu.weight) == 1 ]]
cpus_are "$host_cpus"
limits reset
[[ $(cg memory.max) == 17179869184 ]]
limits
in_vm bash /root/t3-sandbox/test/cpu-priority.sh test-sandbox
# An agent's shell has a pipe on stdin that never closes; snapshot must not
# wait on it. sleep holds no fd of incus exec, so it doesn't keep exec open.
in_vm bash -c 'timeout 60 env T3_SANDBOX_NAME=test-sandbox t3-sandbox snapshot probe < <(sleep 600 </dev/null 2>/dev/null)'
# Not grep -q: it would exit before the listing ends, and pipefail reports
# the SIGPIPE.
in_vm env T3_SANDBOX_NAME=test-sandbox t3-sandbox restore | grep probe >/dev/null
echo "PASS $image"
