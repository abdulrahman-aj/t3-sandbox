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
devices=(kvm vsock vhost-vsock)

if [[ $vms == 1 ]]; then
  # Checked before adding any, so a failure leaves no partial set. The host's
  # Incus loads vhost_vsock (and with it /dev/vsock) when it starts, if
  # /dev/kvm exists then.
  if [[ ! -c /dev/kvm ]]; then
    echo "T3_SANDBOX_VMS=1 needs /dev/kvm on this host: turn on hardware virtualization (VT-x or AMD-V) in" \
      "the firmware and load the kvm_intel or kvm_amd module" >&2
    exit 1
  fi
  if [[ ! -c /dev/vsock || ! -c /dev/vhost-vsock ]]; then
    echo "T3_SANDBOX_VMS=1 needs /dev/vsock and /dev/vhost-vsock on this host: sudo modprobe vhost_vsock" >&2
    exit 1
  fi
fi

# The instance's own devices as YAML: unlike `incus config device list`, whose
# output became a table in Incus 7, its format is stable, and a failed query
# stops the script instead of reading as "no devices".
present=$(incus config device show "$name")
added=
for dev in "${devices[@]}"; do
  # Prefixed, so a device the user added themselves is never touched.
  key=vms-$dev
  has=
  [[ $'\n'$present$'\n' == *$'\n'$key:[[:space:]]* ]] && has=1
  if [[ $vms == 1 && -z $has ]]; then
    # 0666, so the agent user can use it at once, without root. Not
    # required: if the host loses the device (virtualization turned off in
    # the firmware), the sandbox still starts, and `up` can still turn VMs
    # off.
    incus config device add "$name" "$key" unix-char source="/dev/$dev" path="/dev/$dev" mode=0666 required=false >/dev/null
    added=1
  elif [[ $vms != 1 && -n $has ]]; then
    incus config device remove "$name" "$key" >/dev/null
  fi
done
# Each time the sandbox boots, Ubuntu's udev and tmpfiles rules reset kvm and
# vhost-vsock to 0660 group kvm (vsock stays 0666), so the agent user needs
# that group. Processes already running, such as the user manager that runs
# T3, keep their old groups until the sandbox restarts. Devices added just now
# are 0666 until then, but ones there before the last boot aren't. Left in
# the group when VMs are off: without the devices it grants nothing.
if [[ $vms == 1 && " $(incus exec "$name" -- id -nG agent) " != *" kvm "* ]]; then
  incus exec "$name" -- usermod -aG kvm agent
  [[ -n $added ]] || echo "VMs are on, but T3's agents get KVM only after a restart: incus restart $name"
fi
# Incus checks for KVM once, when its daemon starts.
[[ -z $added ]] || echo "VMs are on. If Incus already runs in $name, restart it there: sudo systemctl restart incus"
