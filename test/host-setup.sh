#!/usr/bin/env bash
# Test host setup on another distro: in a throwaway VM, run host/setup.sh and
# host/create.sh (on NixOS, nix/module.nix instead of setup.sh), then check the
# sandbox they made. Covers what `make up` does
# before its Tailscale and sign-in steps, which need a person.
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
incus file push --recursive --create-dirs "$repo/Makefile" "$repo/bin" "$repo/host" "$repo/sandbox" "$repo/nix" \
  "$repo/test" "$vm/root/t3-sandbox/"
# The installed command on NixOS (from the module), the checkout's elsewhere.
cli=/root/t3-sandbox/bin/t3-sandbox

if [[ $image == *nixos* ]]; then
  # The image's channel is configured but not downloaded, and named
  # explicitly: incus exec's environment lacks NIX_PATH even in a login shell.
  in_vm nix-channel --update
  in_vm nixos-rebuild switch -I nixpkgs=/nix/var/nix/profiles/per-user/root/channels/nixos \
    -I nixos-config=/root/t3-sandbox/test/nixos-host.nix
  # Incus starts on its socket, and the preseed waits for it.
  in_vm systemctl start incus-preseed.service
  cli=t3-sandbox
else
  # Twice: the second run must be a no-op that succeeds.
  in_vm bash /root/t3-sandbox/host/setup.sh root 20GiB
  in_vm bash /root/t3-sandbox/host/setup.sh root 20GiB
fi
in_vm bash /root/t3-sandbox/host/create.sh test-sandbox images:ubuntu/26.04

echo "== checks"
in_vm sh -c 'findmnt -no FSTYPE --target /var/lib; incus storage show default | grep -E "^driver|source|size"'
in_vm sh -c 'incus storage show default | grep -qx "driver: btrfs"'
# shellcheck disable=SC2016 # expanded by the sandbox's shell
in_vm incus exec test-sandbox -- su - agent -c \
  'for c in claude codex opencode agy t3 nix docker gh; do command -v $c >/dev/null || { echo "missing $c"; exit 1; }; done; docker run --rm hello-world >/dev/null && echo tools-ok'
in_vm "$cli" version
in_vm env T3_SANDBOX_NAME=test-sandbox "$cli" snapshot probe
in_vm env T3_SANDBOX_NAME=test-sandbox "$cli" restore | grep -q probe
echo "PASS $image"
