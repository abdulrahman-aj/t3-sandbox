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
# The sandbox reaches the internet through its bridge's DNS, but not the
# host (through its bridge or its LAN address), the LAN (the VM's router) or
# another sandbox. Each target must be reachable from elsewhere, or a pass
# would only mean nothing listens there: from a container on the default
# bridge, or the sandbox from the host. The host listens through Incus's API,
# the sandbox through Python's web server.
in_vm incus config set core.https_address :8443
in_vm incus exec test-sandbox -- systemd-run --unit=listener python3 -m http.server 8080
# Nesting, as the sandbox has: without it, AppArmor on an Ubuntu 26.04 host
# stops this image's systemd from booting, so the probe gets no address.
in_vm incus launch images:ubuntu/26.04 probe -c security.nesting=true
in_vm incus launch images:ubuntu/26.04 peer --profile default --profile t3-sandbox
for c in probe peer; do
  # shellcheck disable=SC2016 # expanded by the VM's sh
  in_vm timeout 120 sh -c 'until incus exec "$1" -- getent hosts github.com >/dev/null 2>&1; do sleep 2; done' sh "$c"
done
bridge=$(in_vm incus network get t3-sandbox ipv4.address)
# shellcheck disable=SC2016 # expanded by awk
lan=$(in_vm ip -4 route get 1.1.1.1 | awk '{ for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1) }')
# shellcheck disable=SC2016 # expanded by awk
router=$(in_vm ip -4 route show default | awk '{ print $3; exit }')
# shellcheck disable=SC2016 # expanded by awk
sandbox=$(in_vm incus exec test-sandbox -- ip -4 -o addr show eth0 | awk '{ sub(/\/.*/, "", $4); print $4 }')
fail() { echo "FAIL $*" >&2; exit 1; }
# Whether container $1 opens a TCP connection to address $2.
# shellcheck disable=SC2016 # expanded by the container's bash
connects() { in_vm incus exec "$1" -- timeout 5 bash -c ': <>"/dev/tcp/${0%:*}/${0##*:}"' "$2" 2>/dev/null; }
# Whether container $1 reaches github.com but not address $2. In one exec, so
# a failed exec or a lost network fails the test instead of passing as blocked,
# and only a refused (1) or timed out (124) connection counts as blocked.
# shellcheck disable=SC2016 # expanded by the container's bash
blocked() {
  in_vm incus exec "$1" -- bash -c 'timeout 5 bash -c ": <>/dev/tcp/github.com/443" || exit 2
    timeout 5 bash -c ": <>/dev/tcp/${0%:*}/${0##*:}"; s=$?; [ "$s" = 1 ] || [ "$s" = 124 ]' "$2" 2>/dev/null
}
for target in "${bridge%/*}:8443" "$lan:8443" "$router:53"; do
  connects probe "$target" || fail "a container on the default bridge can't reach $target"
  blocked test-sandbox "$target" || fail "the sandbox reaches $target, or not github.com"
done
# shellcheck disable=SC2016 # expanded by the VM's bash
in_vm timeout 5 bash -c ': <>"/dev/tcp/$0/8080"' "$sandbox" || fail "the host can't reach the sandbox at $sandbox:8080"
blocked peer "$sandbox:8080" || fail "another sandbox reaches the sandbox, or not github.com"
in_vm incus delete --force probe peer

# Re-running up: a NIC set on the sandbox itself must stop it, and without one
# it must succeed, reusing the bridge and ACL it made.
in_vm incus config device override test-sandbox eth0
if in_vm bash "$share/host/create.sh" test-sandbox images:ubuntu/26.04; then fail "up accepted a NIC set on the sandbox"; fi
in_vm incus config device remove test-sandbox eth0
in_vm bash "$share/host/create.sh" test-sandbox images:ubuntu/26.04
blocked test-sandbox "${bridge%/*}:8443" || fail "after a second up, the sandbox reaches the host, or not github.com"

in_vm t3-sandbox version
in_vm env T3_SANDBOX_NAME=test-sandbox t3-sandbox snapshot probe
# Not grep -q: it would exit before the listing ends, and pipefail reports
# the SIGPIPE.
in_vm env T3_SANDBOX_NAME=test-sandbox t3-sandbox restore | grep probe >/dev/null
# Uninstall needs the sandbox gone; destroy would also log out of a tailnet
# this one never joined.
in_vm incus delete --force test-sandbox
echo y | in_vm bash "$share/host/uninstall.sh"
echo "PASS $image"
