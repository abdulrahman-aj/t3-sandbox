#!/usr/bin/env bash
# Test host setup on another distro: in a throwaway VM, install the package
# from `make packages` (on NixOS, nix/module.nix), run its host/setup.sh and
# host/create.sh, then check the sandbox they made. Covers what `t3-sandbox up`
# does except host/connect.sh, whose Tailscale and GitHub logins need a person.
# Needs this host's Incus, about 8 GiB of free RAM and 35 GiB of disk.
# Usage: test/host-setup.sh IMAGE [btrfs|btrfs-legacy], such as
# images:debian/13. For Fedora, use images:fedora/45/cloud: the plain image
# doesn't grow its root to the disk. btrfs puts /var/lib on a btrfs disk of
# its own (not on NixOS). btrfs-legacy also starts from the uncapped pool that
# 0.1.2 and older made there, which migrate-storage then caps. HOST_ONLY=1
# skips sandbox-internal checks that CI runs once in test/sandbox-ci.sh.
set -euo pipefail

image=${1:?usage: host-setup.sh IMAGE [btrfs|btrfs-legacy]}
btrfs=${2:-}
repo=$(cd "$(dirname "$0")/.." && pwd)
vm=t3s-test-$(tr -c 'a-z0-9\n' - <<<"${image#*:}")
# A login shell: on NixOS, incus exec otherwise has no PATH or NIX_PATH.
in_vm() { incus exec "$vm" -- /bin/sh -lc '"$@"' sh "$@"; }

# Secure Boot off: some images (NixOS) refuse it. The VM's disks skip QEMU's
# direct I/O and flushes (io.cache=unsafe): Incus's default sends every fsync
# in the sandbox, of which dpkg makes thousands, through to the runner's
# throttled disk, and package installs took minutes. Everything inside the VM
# runs the same, orderly reboots included; a crash of the runner's OS or host
# could lose the VM's writes, which no check here depends on.
incus init "$image" "$vm" --vm -c limits.cpu=4 -c limits.memory=8GiB -c security.secureboot=false \
  -d root,size=30GiB -d root,io.cache=unsafe
# KEEP=1 leaves the VM (and its btrfs volume) for debugging; delete them with
# `incus delete --force` and `incus storage volume delete`.
[[ -n ${KEEP:-} ]] || trap 'incus delete --force "$vm"' EXIT
# Bigger than the 12 GiB pool plus the sandbox, so an uncapped pool on it
# fails the fill test below.
if [[ -n $btrfs ]]; then
  incus storage volume create default "$vm" --type=block size=40GiB
  [[ -n ${KEEP:-} ]] || trap 'incus delete --force "$vm"; incus storage volume delete default "$vm"' EXIT
  incus config device add "$vm" btrfs disk pool=default source="$vm" io.cache=unsafe
fi
incus start "$vm"

timeout 300 sh -c "until incus exec $vm -- /bin/sh -lc 'getent hosts github.com' >/dev/null 2>&1; do sleep 3; done"
# Boot services must finish first: Arch's pacman-init.service sets up the
# keyring that pacman checks packages with, and a half-built one fails them
# as "unknown trust". Degraded counts as booted.
in_vm timeout 300 systemctl is-system-running --wait || true
incus file push --recursive --create-dirs "$repo/Makefile" "$repo/bin" "$repo/completions" "$repo/host" "$repo/package" "$repo/sandbox" "$repo/nix" \
  "$repo/test" "$repo/out/packages" "$vm/root/t3-sandbox/"
share=/usr/share/t3-sandbox
# Free space on the filesystem that holds Incus's storage, taken before the
# pool exists, for the fill test at the end.
host_free() { in_vm df -B1 --output=avail /var/lib | tail -1; }

if [[ $image == *nixos* ]]; then
  # The image's channel is configured but not downloaded, and named
  # explicitly: incus exec's environment lacks NIX_PATH even in a login shell.
  in_vm nix-channel --update
  in_vm nixos-rebuild switch -I nixpkgs=/nix/var/nix/profiles/per-user/root/channels/nixos \
    -I nixos-config=/root/t3-sandbox/test/nixos-host.nix
  before=$(host_free)
  # Incus starts on its socket, and the preseed waits for it.
  in_vm systemctl start incus-preseed.service
  # shellcheck disable=SC2016 # expanded in the VM
  share=$(in_vm sh -c 'readlink -f "$(command -v t3-sandbox)"' | sed 's|/bin/[^/]*$|/share/t3-sandbox|')
else
  # Installed, then reinstalled, which each package manager runs as an
  # upgrade.
  case $image in
    *debian* | *ubuntu*)
      if [[ -n ${CI:-} ]]; then
        in_vm install -D -m 0755 /root/t3-sandbox/test/ci-apt-get.sh /usr/local/bin/apt-get
      fi
      install='apt-get update && apt-get install -y /root/t3-sandbox/packages/*.deb'
      reinstall='apt-get install -y --reinstall /root/t3-sandbox/packages/*.deb' ;;
    *fedora*)
      install='dnf install -y /root/t3-sandbox/packages/*.rpm'
      reinstall='dnf reinstall -y /root/t3-sandbox/packages/*.rpm' ;;
    *arch*)
      # The image's kernel.org mirrors stall at times; Arch's geo mirror first.
      # shellcheck disable=SC2016 # pacman's variables
      in_vm sh -c 'printf "Server = %s\n" "https://geo.mirror.pkgbuild.com/\$repo/os/\$arch" | cat - /etc/pacman.d/mirrorlist >/tmp/m && mv /tmp/m /etc/pacman.d/mirrorlist'
      install='pacman -Syu --noconfirm && pacman -U --noconfirm /root/t3-sandbox/packages/*.pkg.tar.zst'
      reinstall='pacman -U --noconfirm /root/t3-sandbox/packages/*.pkg.tar.zst' ;;
    *) echo "no package for $image" >&2; exit 1 ;;
  esac
  # The package says to run up after an upgrade, for hosts without a tray,
  # but not after the first install. Matched on the command it names, not
  # its wording: `t3-sandbox up` as words, which "t3-sandbox upgraded" isn't.
  out=$(in_vm sh -c "$install" 2>&1) || { echo "$out"; exit 1; }
  echo "$out"
  ! grep -qw 't3-sandbox up' <<<"$out" || { echo "the first install said to run up" >&2; exit 1; }
  out=$(in_vm sh -c "$reinstall" 2>&1) || { echo "$out"; exit 1; }
  echo "$out"
  grep -qw 't3-sandbox up' <<<"$out" || { echo "the upgrade didn't say to run up" >&2; exit 1; }
  # A packaged t3-sandbox updates with the system's packages, unlike a
  # `make install` copy.
  [[ $(in_vm bash /usr/share/t3-sandbox/host/upgrade.sh command) == sudo\ * ]] ||
    { echo "the package's update isn't the system upgrade" >&2; exit 1; }
  if [[ -n $btrfs ]]; then
    # After the install, which brings btrfs-progs, and with Incus stopped:
    # some distros start it on install. Copied, then mounted by the reboot
    # below, so no running service keeps files on the old /var/lib.
    # shellcheck disable=SC2016 # expanded in the VM
    in_vm sh -c 'systemctl stop incus.service incus.socket;
      dev=$(readlink -f /dev/disk/by-id/*incus_btrfs) && mkfs.btrfs -q "$dev" && mount "$dev" /mnt &&
      cp -a /var/lib/. /mnt/ && umount /mnt &&
      echo "UUID=$(blkid -s UUID -o value "$dev") /var/lib btrfs defaults 0 0" >>/etc/fstab'
  fi
  # Installing can upgrade the kernel (Arch), which needs the reboot that
  # setup.sh asks for.
  # shellcheck disable=SC2016 # expanded in the VM
  if [[ -n $btrfs ]] || ! in_vm sh -c '[ -d "/usr/lib/modules/$(uname -r)" ]'; then
    incus restart "$vm"
    timeout 300 sh -c "until incus exec $vm -- /bin/sh -lc 'getent hosts github.com' >/dev/null 2>&1; do sleep 3; done"
  fi
  before=$(host_free)
  if [[ $btrfs == btrfs-legacy ]]; then
    in_vm systemctl start incus.socket incus.service
    # What host/setup.sh made on a btrfs /var/lib until 0.1.2.
    in_vm incus storage create default btrfs source=/var/lib/incus/storage-pools/default </dev/null
  fi
  # Twice: the second run must be a no-op that succeeds. 12 GiB, not the
  # default, so the fill test below writes less: it proves the cap either way.
  in_vm bash "$share/host/setup.sh" root 12GiB
  in_vm bash "$share/host/setup.sh" root 12GiB
fi

in_vm heavy --help >/dev/null

echo "== link timer"
if [[ $image != *nixos* ]]; then
  in_vm useradd -m link-probe
fi
link_uid=$(in_vm id -u link-probe)
link_ctl() {
  in_vm timeout 30 runuser -u link-probe -- env XDG_RUNTIME_DIR="/run/user/$link_uid" systemctl --user "$@"
}
# Incus exec has no login session. Lingering starts a real user manager and
# keeps it running through package removal.
in_vm loginctl enable-linger link-probe
in_vm systemctl start "user@$link_uid.service"
link_ctl is-system-running --wait || true
link_ctl is-enabled t3-sandbox-link.timer
link_ctl is-active t3-sandbox-link.timer
link_ctl start t3-sandbox-link.service
# Trusted journal fields select service output, without systemd's own messages.
link_output=$(in_vm journalctl -b -q -o cat _UID="$link_uid" _SYSTEMD_USER_UNIT=t3-sandbox-link.service)
[[ -z $link_output ]] || { echo "$link_output" >&2; exit 1; }

sandbox_image=images:ubuntu/26.04
if [[ -n ${CI:-} ]]; then
  ci_image="t3s-ci-ubuntu-$$"
  in_vm bash /root/t3-sandbox/test/ci-apt-get.sh prepare-image "$ci_image"
  sandbox_image=$ci_image
fi
in_vm bash "$share/host/create.sh" test-sandbox "$sandbox_image"
[[ -z ${CI:-} ]] || in_vm incus image delete "$ci_image"
# An agent's shell has a pipe on stdin that never closes; snapshot must not
# wait on it. sleep holds no fd of incus exec, so it doesn't keep exec open.
in_vm bash -c 'timeout 60 env T3_SANDBOX_NAME=test-sandbox t3-sandbox snapshot probe < <(sleep 600 </dev/null 2>/dev/null)'
if [[ $btrfs == btrfs-legacy ]]; then
  echo y | in_vm env T3_SANDBOX_NAME=test-sandbox T3_SANDBOX_POOL_SIZE=12GiB t3-sandbox migrate-storage
  # The checks below need the restarted sandbox's services, Docker among them.
  # systemctl answers once systemd has created its socket.
  in_vm timeout 120 sh -c 'until incus exec test-sandbox -- test -S /run/systemd/private; do sleep 1; done'
  in_vm incus exec test-sandbox -- timeout 300 systemctl is-system-running --wait || true
fi

echo "== checks"
in_vm sh -c 'findmnt -no FSTYPE --target /var/lib; incus storage show default | grep -E "^driver|source|size"'
in_vm sh -c 'incus storage show default | grep -qx "driver: btrfs"'
# shellcheck disable=SC2016 # expanded by the sandbox's shell
in_vm incus exec test-sandbox -- su - agent -c \
  'for c in claude codex opencode agy t3 nix docker gh; do command -v $c >/dev/null || { echo "missing $c"; exit 1; }; done; docker run --rm hello-world >/dev/null && echo tools-ok' ||
  { in_vm incus exec test-sandbox -- systemctl status docker containerd --no-pager -n 30; exit 1; }
# The agent toolbox and its config, and the agent's PATH from every way in.
if [[ -z ${HOST_ONLY:-} ]]; then
  in_vm bash /root/t3-sandbox/test/sandbox.sh test-sandbox
fi
# T3 runs without any Tailscale login, on loopback only, so Tailscale Serve is
# its one way out. Retries while it starts.
t3_on_loopback_only() {
  local ip ips
  in_vm incus exec test-sandbox -- curl -fsS -o /dev/null --retry 90 --retry-delay 2 --retry-all-errors \
    --retry-max-time 180 http://127.0.0.1:3773/ ||
    { in_vm incus exec test-sandbox -- su - agent -c 't3 service status; find ~/.t3 -name boot-service.log -exec tail -n 40 {} +'; return 1; }
  # Standalone, so a failed or empty listing fails instead of checking nothing.
  ips=$(in_vm incus exec test-sandbox -- hostname -I)
  [[ $ips == *[0-9a-f]* ]] || { echo "the sandbox has no address but loopback" >&2; return 1; }
  for ip in $ips; do
    [[ $ip != *:* ]] || ip="[$ip]"
    if in_vm incus exec test-sandbox -- curl -s -o /dev/null --max-time 5 "http://$ip:3773/"; then
      echo "T3 answers on $ip" >&2
      return 1
    fi
  done
}
t3_on_loopback_only
fail() { echo "FAIL $*" >&2; exit 1; }
if [[ -z ${HOST_ONLY:-} ]]; then
# The end of `up`, after connect.sh: with no terminal and nothing on stdin, it
# finishes with no agent signed in. Through sudo with your PATH, as on the
# first `up`, so it finds an opencode outside sudo's secure_path (a fake one
# here) and copies its OpenCode Go key into the sandbox.
all_agents=claude,codex,agy,opencode
in_vm install -D -m 0755 /root/t3-sandbox/test/fake-opencode.sh /opt/fake-opencode/opencode
# shellcheck disable=SC2016 # expanded in the VM
in_vm sh -c 'timeout 120 sudo bash "$1" test-sandbox "$2" up "/opt/fake-opencode:$PATH"' sh \
  "$share/host/sign-ins.sh" "$all_agents" </dev/null
in_vm incus exec test-sandbox -- su - agent -c 'opencode auth list | grep -q "OpenCode Go"'
# doctor's sign-in report has a line per agent and doesn't fail.
[[ $(in_vm timeout 120 bash "$share/host/sign-ins.sh" test-sandbox "$all_agents" doctor </dev/null | wc -l) == 4 ]]
# Without the key, OpenCode Go isn't reported signed in, even though T3's
# cached status says so whenever opencode lists its free models.
in_vm incus exec test-sandbox -- su - agent -c \
  "opencode auth logout 'OpenCode Go' cred_0testsandboxfakekey0000000 </dev/null >/dev/null &&
   mkdir -p ~/.t3/caches && echo '{\"auth\":{\"status\":\"authenticated\"}}' >~/.t3/caches/opencode.json"
report=$(in_vm bash "$share/host/sign-ins.sh" test-sandbox opencode doctor </dev/null)
[[ -n $report && $report != ok* ]] || { echo "doctor reported OpenCode Go as: $report" >&2; exit 1; }
# `up` and `pair` print one pairing link and nothing else, at the sandbox's
# tailnet address, which a fake tailscale stands in for.
in_vm incus file push /root/t3-sandbox/test/fake-tailscale.sh test-sandbox/tmp/fake-tailscale.sh
in_vm incus exec test-sandbox -- install -o agent -g agent -m 0755 /tmp/fake-tailscale.sh /home/agent/.local/bin/tailscale
# Also on a sandbox that an older version set up, without pair.sh in it.
in_vm incus exec test-sandbox -- rm /usr/local/share/t3-sandbox/pair.sh
link=$(in_vm env T3_SANDBOX_NAME=test-sandbox t3-sandbox pair </dev/null)
in_vm incus exec test-sandbox -- rm /home/agent/.local/bin/tailscale
[[ $link =~ ^https://test-sandbox\.example\.ts\.net/pair#token=[^[:space:]]+$ ]] ||
  { echo "expected one pairing link, got: $link" >&2; exit 1; }
# A bad agent name on any line of T3_SANDBOX_AGENTS stops `up` before it
# changes anything, the applied version included.
in_vm incus config set test-sandbox user.t3-sandbox.version=0.0.1
if out=$(in_vm env T3_SANDBOX_NAME=test-sandbox T3_SANDBOX_AGENTS=$'claude\nnope' timeout 60 t3-sandbox up 2>&1 </dev/null); then
  echo "up accepted T3_SANDBOX_AGENTS with a bad name on its second line" >&2
  exit 1
fi
[[ $out == *T3_SANDBOX_AGENTS* ]] || { echo "up failed for another reason: $out" >&2; exit 1; }
[[ $(in_vm incus config get test-sandbox user.t3-sandbox.version) == 0.0.1 ]] ||
  { echo "a failed up recorded its version as applied" >&2; exit 1; }

echo "== worker choice"
worker() { in_vm env T3_SANDBOX_NAME=test-sandbox "$@" </dev/null; }
[[ $(worker t3-sandbox worker) == no ]] || fail "an instance without a worker setting opted in"
worker t3-sandbox worker yes
[[ $(worker T3_SANDBOX_WORKER=no t3-sandbox worker) == yes ]] || fail "worker didn't persist the Incus override"
worker t3-sandbox worker reset
[[ $(worker t3-sandbox worker) == no ]] || fail "worker reset didn't restore the default"

echo "== update checks"
# What the trays show (t3-sandbox _status) and doctor's info lines, for an
# installed version given as $2, with the cache in $1. A proxy that refuses
# stands in for GitHub being unreachable.
unreachable=(HTTPS_PROXY=http://127.0.0.1:1 https_proxy=http://127.0.0.1:1)
status() { in_vm env XDG_CACHE_HOME="/tmp/cache-$1" "${@:3}" bash "$share/host/status.sh" test-sandbox "$2"; }
update() { status "$@" | sed -n 's/^update=//p'; }
doctor_infos() { in_vm env XDG_CACHE_HOME=/tmp/cache-doctor "${@:2}" bash "$share/host/status.sh" test-sandbox "$1" doctor | grep -c '^info '; }
expect() { [[ $2 == "$3" ]] || { echo "FAIL $1: got '$2', expected '$3'" >&2; exit 1; }; }
in_vm incus config set test-sandbox user.t3-sandbox.version=999.9.0
# Newer than any release, so only the applied version decides. 999.10 sorts
# after 999.9 as versions, not as text.
expect "installed but not applied" "$(update a 999.10.0)" up
expect "installed and applied" "$(update a 999.9.0)" ''
expect "an older version installed, as after a rollback" "$(update a 999.8.0)" up
expect "doctor, installed but not applied" "$(doctor_infos 999.10.0)" 1
expect "doctor, nothing to do" "$(doctor_infos 999.9.0)" 0
# GitHub's latest release is newer than 0.0.1, here applied as well.
in_vm incus config set test-sandbox user.t3-sandbox.version=0.0.1
expect "a newer release" "$(update b 0.0.1)" release
[[ -n $(status b 0.0.1 | sed -n 's/^latest=//p') ]] || { echo "FAIL no latest release" >&2; exit 1; }
# The trays reuse the answer, even while GitHub is unreachable.
expect "a newer release, cached" "$(update b 0.0.1 "${unreachable[@]}")" release
expect "an unreachable GitHub" "$(update c 0.0.1 "${unreachable[@]}")" ''
in_vm incus config set test-sandbox user.t3-sandbox.version=0.0.0
expect "doctor, a newer release and one not applied" "$(doctor_infos 0.0.1)" 2
expect "doctor, an unreachable GitHub" "$(doctor_infos 0.0.1 "${unreachable[@]}")" 1
# doctor shows the lines first, even for a sandbox that doesn't exist.
out=$(in_vm bash "$share/host/doctor.sh" no-sandbox claude 0.0.1 2>&1) && { echo "doctor passed with no sandbox" >&2; exit 1; }
[[ $out == info* && $out == *FAIL* ]] || { echo "FAIL doctor with no sandbox printed: $out" >&2; exit 1; }
fi
# KVM: create.sh passed the devices in, and its own check passed. With
# -accel kvm, QEMU exits non-zero unless it can create and run a KVM guest
# (here just its firmware) as the agent user.
in_vm incus exec test-sandbox -- sh -c 'apt-get install -yq --no-install-recommends qemu-system-x86 >/dev/null'
# Its arguments run a shell command, given last, as the agent user.
vms_work() {
  "$@" '(sleep 2; echo quit) | qemu-system-x86_64 -accel kvm -m 64 -display none -monitor stdio >/dev/null'
  # shellcheck disable=SC2016 # expanded in the sandbox
  "$@" 'for d in vsock vhost-vsock; do [ -c /dev/$d ] && exec 3<>/dev/$d || exit 1; done'
}
as_agent() { in_vm incus exec test-sandbox -- su - agent -c "$1"; }
as_agent_service() { as_agent "systemd-run --user --wait --pipe --quiet sh -c $(printf %q "$1")"; }
wait_for_sandbox() {
  in_vm timeout 120 sh -c 'until incus exec test-sandbox -- test -S /run/systemd/private; do sleep 1; done'
  in_vm incus exec test-sandbox -- timeout 300 systemctl is-system-running --wait || true
}
restart_sandbox() {
  in_vm incus restart test-sandbox
  wait_for_sandbox
}
vms_work as_agent_service
# An agent older than doctor expects, under the "latest" that mise.toml asks
# for: here an OpenCode from before --standalone, which doctor's check fails
# on and names up as the fix. The up below updates it.
# shellcheck disable=SC2016 # expanded in the sandbox
if [[ -z ${HOST_ONLY:-} ]]; then
  if ! as_agent 'mise uninstall --all opencode && mise use -g opencode@1.19.6 &&
    sed -i "s/^opencode = .*/opencode = \"latest\"/" ~/.config/mise/config.toml' >/dev/null 2>&1 ||
    as_agent 'bash /usr/local/share/t3-sandbox/agents-told.sh opencode' >/dev/null; then
    fail "couldn't set up an OpenCode that doctor's check fails on"
  fi
fi
# This host VM has no GPU. Give Incus character devices that exercise the
# same pass-through and access rules. Restrict one to render, as udev can
# after boot, and let up discover the other one.
in_vm mkdir -p /dev/dri
in_vm mknod /dev/dri/renderD190 c 1 3
in_vm mknod /dev/dri/renderD191 c 1 5
in_vm mknod /dev/dri/card199 c 1 7
render_gid=$(in_vm incus exec test-sandbox -- getent group render | cut -d: -f3)
in_vm incus config device add test-sandbox vms-renderD190 unix-char \
  source=/dev/dri/renderD190 path=/dev/dri/renderD190 mode=0660 gid="$render_gid" required=false
# A sandbox from before VMs were always on: agent isn't in the kvm group, and
# after a boot the devices are 0660 group kvm, so T3's agents can't use them.
# up repairs that without a restart of the sandbox.
in_vm incus exec test-sandbox -- gpasswd -d agent kvm >/dev/null
restart_sandbox
if as_agent_service 'exec 3<>/dev/kvm' 2>/dev/null; then fail "T3's agents opened /dev/kvm without the kvm group"; fi
in_vm bash "$share/host/create.sh" test-sandbox images:ubuntu/26.04
vms_work as_agent_service
as_agent_service 'exec 3<>/dev/dri/renderD190 4<>/dev/dri/renderD191; test ! -e /dev/dri/card199'
if in_vm incus exec test-sandbox -- runuser -u nobody -- sh -c 'exec 3<>/dev/dri/renderD190' 2>/dev/null; then
  fail "up changed access to the custom render device"
fi
if [[ -z ${HOST_ONLY:-} ]]; then
  as_agent 'bash /usr/local/share/t3-sandbox/agents-told.sh opencode' || fail "up didn't update an outdated OpenCode"
fi
# An upgrade interrupted after it added the group, or a sandbox that had
# T3_SANDBOX_VMS=1 and never restarted: agent is in the kvm group, but its
# user manager started without it. up restarts the manager.
in_vm incus exec test-sandbox -- gpasswd -d agent kvm >/dev/null
# shellcheck disable=SC2016 # expanded in the sandbox
in_vm incus exec test-sandbox -- sh -c 'systemctl restart "user@$(id -u agent).service"'
in_vm incus exec test-sandbox -- usermod -aG kvm agent
if as_agent_service 'exec 3<>/dev/kvm' 2>/dev/null; then fail "a user manager without the kvm group opened /dev/kvm"; fi
in_vm mknod /dev/dri/renderD192 c 1 5
in_vm bash "$share/host/create.sh" test-sandbox images:ubuntu/26.04
vms_work as_agent_service
# T3 and its agents know they're in a sandbox.
# shellcheck disable=SC2016 # expanded in the sandbox
as_agent '[ "$T3_SANDBOX" = 1 ]' || fail "a login lacks T3_SANDBOX"
# shellcheck disable=SC2016 # expanded in the sandbox
as_agent 'pid=$(systemctl --user show -p MainPID --value t3code.service) && tr "\0" "\n" </proc/$pid/environ | grep -qx T3_SANDBOX=1' ||
  fail "T3's process lacks T3_SANDBOX"
# Booting resets the devices' modes and owners. Checked from a login and from
# the agent's user manager, which T3 and its agents run under.
# Remove the fake node while stopped because it shares /dev/zero's device
# number, and hot-unplug would also revoke access to /dev/zero.
in_vm incus stop test-sandbox
in_vm rm /dev/dri/renderD191
in_vm incus start test-sandbox
wait_for_sandbox
vms_work as_agent
vms_work as_agent_service
as_agent_service 'exec 3<>/dev/dri/renderD190 4<>/dev/dri/renderD192; test ! -e /dev/dri/renderD191'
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
# The defaults: every CPU, cpu.weight 1 (low priority), and a memory limit of
# 16 GiB or, on a host as small as this VM, less than its RAM, with room left
# for the host.
default_memory=$(cg memory.max)
# shellcheck disable=SC2016 # awk's fields
ram=$(($(in_vm awk '$1 == "MemTotal:" { print $2 }' /proc/meminfo) * 1024))
((default_memory <= 16 << 30 && default_memory < ram - (1 << 30) && default_memory >= ram / 2)) ||
  fail "the default memory limit is $default_memory bytes on a host with $ram"
[[ $(cg cpu.weight) == 1 ]]
cpus_are "$host_cpus"
init=$(pid)
limits memory=4GiB cpus=2 priority=normal
[[ $(cg memory.max) == 4294967296 && $(cg cpu.weight) == 100 ]]
cpus_are 2
[[ $(pid) == "$init" ]]
for bad in memory=4 memory=lots cpus=0 "cpus=$((host_cpus + 1))" priority=high disk=1GiB; do
  if limits "$bad" 2>/dev/null; then echo "accepted $bad" >&2; exit 1; fi
done
# 2 GiB in tmpfs, which the kernel can't reclaim, so a 1 GiB limit is refused,
# and with it the rest of the command: limits is all or nothing.
in_vm incus exec test-sandbox -- sh -c 'head -c 2G /dev/zero >/dev/shm/fill'
if limits memory=1GiB cpus=1 priority=low; then echo "accepted a limit below use" >&2; exit 1; fi
in_vm incus exec test-sandbox -- rm /dev/shm/fill
[[ $(cg memory.max) == 4294967296 && $(cg cpu.weight) == 100 && $(pid) == "$init" ]]
[[ $(in_vm incus config get test-sandbox limits.cpu) == 2 ]]
in_vm incus restart test-sandbox
# Boot work would skew the CPU measurement below.
in_vm timeout 120 sh -c 'until incus exec test-sandbox -- test -S /run/systemd/private; do sleep 1; done'
in_vm incus exec test-sandbox -- timeout 300 systemctl is-system-running --wait || true
# T3 comes back by itself, as after a host reboot.
t3_on_loopback_only
[[ $(cg memory.max) == 4294967296 && $(cg cpu.weight) == 100 ]]
cpus_are 2
# reset drops the overrides and applies the settings as they are now, also
# to a sandbox from 0.1.2, which had its memory limit on the profile.
in_vm incus profile set t3-sandbox limits.memory=16GiB
in_vm incus config unset test-sandbox limits.memory
in_vm env T3_SANDBOX_NAME=test-sandbox T3_SANDBOX_MEMORY=6GiB t3-sandbox limits reset
[[ $(cg memory.max) == 6442450944 && $(cg cpu.weight) == 1 ]]
cpus_are "$host_cpus"
in_vm incus profile unset t3-sandbox limits.memory
limits reset
[[ $(cg memory.max) == "$default_memory" ]]
limits
in_vm bash /root/t3-sandbox/test/cpu-priority.sh test-sandbox
# Upgrading from 0.1.2, `up` gives every instance that inherits the memory
# limit from the shared profile its own copy before removing it there, and
# keeps overrides.
in_vm incus profile set t3-sandbox limits.memory=16GiB
in_vm incus config unset test-sandbox limits.memory
in_vm sh -c 'incus create images:ubuntu/26.04 legacy --profile default --profile t3-sandbox </dev/null'
limits cpus=2
# Also T3_SANDBOX_AGENTS: this run picks two agents, so the other two stop
# running. Run, not looked up: mise keeps a version that a process (here T3's
# provider check) still uses, and its shim, until nothing does.
if [[ -z ${HOST_ONLY:-} ]]; then
  in_vm bash "$share/host/create.sh" test-sandbox images:ubuntu/26.04 '' '' '' claude,opencode
  in_vm incus exec test-sandbox -- su - agent -c \
    'claude --version && opencode --version && ! codex --version && ! agy --version' >/dev/null 2>&1
  [[ $(in_vm bash "$share/host/sign-ins.sh" test-sandbox claude,opencode doctor </dev/null | wc -l) == 2 ]]
else
  in_vm bash "$share/host/create.sh" test-sandbox images:ubuntu/26.04
fi
[[ $(in_vm incus config get legacy limits.memory) == 16GiB && -z $(in_vm incus profile get t3-sandbox limits.memory) ]]
[[ $(cg memory.max) == "$default_memory" ]]
cpus_are 2
limits reset
in_vm incus delete legacy
# Not grep -q: it would exit before the listing ends, and pipefail reports
# the SIGPIPE.
in_vm env T3_SANDBOX_NAME=test-sandbox t3-sandbox restore | grep probe >/dev/null
# The desktop starts on demand, an agent can drive it, and stopping it leaves
# nothing running.
if [[ -z ${HOST_ONLY:-} ]]; then
  in_vm env T3_SANDBOX_NAME=test-sandbox t3-sandbox desktop
  in_vm incus file push /root/t3-sandbox/test/desktop-agent.sh test-sandbox/tmp/desktop-agent.sh
  in_vm incus exec test-sandbox -- su - agent -c 'bash /tmp/desktop-agent.sh'
  in_vm env T3_SANDBOX_NAME=test-sandbox t3-sandbox desktop stop
  in_vm incus exec test-sandbox -- sh -c '! pgrep -u agent -f "Xvnc|websockify|xfce4-session|xfconfd"'
fi

echo "== stay awake"
# The service that the package (on NixOS, the module) installs holds a logind
# idle inhibitor while the sandbox runs, without a login session: the VM has
# none. Counted by WHO and WHAT, the first and sixth columns; fails if it
# can't list them.
inhibitors() {
  local out
  out=$(in_vm systemd-inhibit --list --no-legend --no-pager) || return 1
  awk '$1 == "t3-sandbox" && $6 == "idle"' <<<"$out" | wc -l
}
# Polls: the service checks every 30 seconds as installed, every second with
# the drop-in below.
inhibitors_are() {
  for _ in $(seq 120); do
    [[ $(inhibitors) == "$1" ]] && return
    sleep 1
  done
  echo "expected $1 idle inhibitors from t3-sandbox, found $(inhibitors)" >&2
  in_vm systemctl status t3-sandbox-stay-awake --no-pager -n 30 || true
  return 1
}
awake() { in_vm bash "$share/host/stay-awake.sh" set test-sandbox "$@"; }
# T3_SANDBOX_STAY_AWAKE unset, then 0, with the service as the install left
# it: running, and polling at its own interval.
awake ''
inhibitors_are 1
awake 0
inhibitors_are 0
# The rest checks every second instead of 30, from a drop-in under /run
# (writable on NixOS too), which the reboot at the end removes, so the last
# check runs the service as installed again.
in_vm sh -c 'mkdir -p /run/systemd/system/t3-sandbox-stay-awake.service.d &&
  printf "[Service]\nEnvironment=T3_SANDBOX_STAY_AWAKE_POLL=1\n" >/run/systemd/system/t3-sandbox-stay-awake.service.d/ci.conf &&
  systemctl daemon-reload && systemctl restart t3-sandbox-stay-awake'
# A typo, then 1.
if awake off 2>/dev/null; then echo "accepted T3_SANDBOX_STAY_AWAKE=off" >&2; exit 1; fi
awake 1
inhibitors_are 1
in_vm incus stop test-sandbox
inhibitors_are 0
in_vm incus start test-sandbox
inhibitors_are 1
# After a host reboot, Incus starts the sandbox (boot.autostart) and systemd
# the service.
incus restart "$vm"
timeout 300 sh -c "until incus exec $vm -- /bin/sh -lc 'getent hosts github.com' >/dev/null 2>&1; do sleep 3; done"
inhibitors_are 1

echo "== disk cap"
# Write 3 GiB and keep it only in a snapshot, then fill the sandbox until its
# disk is full. Since before the pool existed, the host has lost at most the
# pool's 12 GiB, snapshots included, plus 2 GiB for Incus's image store and
# database. (Incus can't snapshot a full sandbox: it fails to write
# backup.yaml.)
in_vm incus exec test-sandbox -- sh -c 'dd if=/dev/urandom of=/fill bs=1M count=3072 2>/dev/null && sync'
in_vm incus snapshot create test-sandbox fill </dev/null
in_vm incus exec test-sandbox -- rm /fill
# dd stops when the disk is full.
in_vm incus exec test-sandbox -- sh -c 'dd if=/dev/urandom of=/fill bs=1M 2>/dev/null; sync'
# Under 1 GiB left: the fill stopped at the limit, not for another reason.
left=$(in_vm incus exec test-sandbox -- df -B1 --output=avail / | tail -1)
((left < 1 << 30)) || { echo "the fill stopped with $((left >> 20)) MiB left" >&2; exit 1; }
after=$(host_free)
lost=$((before - after))
echo "the host lost $((lost >> 20)) MiB to a full sandbox and its snapshots"
((lost <= 14 << 30)) || { echo "more than the 12 GiB pool" >&2; exit 1; }
# Also when the sandbox filled the host before reaching 12 GiB.
((after >= 1 << 30)) || { echo "the host has $((after >> 20)) MiB left" >&2; exit 1; }
# Uninstall needs the sandbox gone; destroy would also log out of a tailnet
# this one never joined.
in_vm incus delete --force test-sandbox
if [[ $image == *debian* || $image == *ubuntu* ]]; then
  # The reboot above must have left the timer running before removal.
  link_ctl is-active t3-sandbox-link.timer
fi
echo y | in_vm bash "$share/host/uninstall.sh"
if [[ $image == *debian* || $image == *ubuntu* ]]; then
  # A query must succeed against the still-running manager.
  [[ $(link_ctl show -p ActiveState --value t3-sandbox-link.timer) == inactive ]]
fi
echo "PASS $image${btrfs:+ ($btrfs)}"
