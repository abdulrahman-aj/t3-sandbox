#!/usr/bin/env bash
# Give the sandbox what nested VMs need (VMS=1), or take it away (anything
# else). Idempotent both ways. Incus hot-plugs these devices into a running
# container, so this needs no restart; VMs already running keep their open
# devices until they stop.
set -euo pipefail

name=${1:?usage: vms.sh NAME VMS}
vms=${2-}

# QEMU needs only kvm. Incus in the sandbox also needs vsock and vhost-vsock
# for its VM agent: it refuses to run VMs without /dev/vsock and fails to
# start one without /dev/vhost-vsock. vhost-net is left out: without it QEMU
# does networking in userspace, slower but working. security.nesting, which
# Incus inside also needs, is already on for Docker (profile.yaml).
for dev in kvm vsock vhost-vsock; do
  # Not `incus config device list`, whose output became a table in Incus 7.
  has=
  incus config device get "$name" "$dev" source >/dev/null 2>&1 && has=1
  if [[ $vms == 1 && -z $has ]]; then
    # The host's Incus loads vhost_vsock (and with it /dev/vsock) at start
    # whenever /dev/kvm exists, so in practice only kvm is ever missing.
    if [[ ! -c /dev/$dev ]]; then
      echo "T3_SANDBOX_VMS=1 needs /dev/$dev on this host: turn on hardware virtualization (VT-x or AMD-V) in" \
        "the firmware, load the kvm_intel or kvm_amd module, then restart Incus" >&2
      exit 1
    fi
    # 0666 as on the host, so the agent user can use KVM without root.
    incus config device add "$name" "$dev" unix-char source="/dev/$dev" path="/dev/$dev" mode=0666 >/dev/null
  elif [[ $vms != 1 && -n $has ]]; then
    incus config device remove "$name" "$dev" >/dev/null
  fi
done
