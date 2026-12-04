#!/usr/bin/env bash
# Create the sandbox container if missing, then (re)run provisioning.
# Re-running updates the profile and provisioning on an existing sandbox.
set -euo pipefail
# Nothing here reads input, but incus profile create and launch read YAML
# config from a non-terminal stdin, so an agent's open pipe would stall them.
exec </dev/null

usage="usage: create.sh NAME IMAGE [MEMORY CPUS PRIORITY [AGENTS [KEY=VALUE...]]]"
name=${1:?$usage}
image=${2:?$usage}
repo=$(cd "$(dirname "$0")/.." && pwd)
settings=("${3-}" "${4-}" "${5-}")
agents=${6-}
overrides=()
for answer in "${@:7}"; do overrides+=(--config "user.t3-sandbox.$answer"); done

# Checked before anything changes. The host's Incus loads vhost_vsock (and
# with it /dev/vsock) when it starts, if /dev/kvm exists then.
if [[ ! -c /dev/kvm ]]; then
  echo "t3-sandbox needs /dev/kvm on this host: turn on hardware virtualization (VT-x or AMD-V) in the firmware" \
    "and load the kvm_intel or kvm_amd module" >&2
  exit 1
fi
if [[ ! -c /dev/vsock || ! -c /dev/vhost-vsock ]]; then
  echo "t3-sandbox needs /dev/vsock and /dev/vhost-vsock on this host: sudo modprobe vhost_vsock" >&2
  exit 1
fi

# The sandbox gets a bridge of its own, so the ACL that keeps it off the host
# and LAN applies to nothing else. On the bridge, not the sandbox's NIC: a
# NIC's ACL rejects DNS to the bridge on Incus 6.0.4 (Debian 13's), while the
# bridge always lets its DHCP and DNS through. Created here, not by setup.sh,
# so `up` adds it to hosts set up before it existed.
# user.t3-sandbox=true marks the ACL and bridge as made here: a same-named one
# from elsewhere is refused, not reused without the ACL or overwritten, and
# uninstall.sh deletes only marked ones.
ours() { [[ $(incus "$@" get t3-sandbox user.t3-sandbox 2>/dev/null) == true ]]; }
refuse() {
  echo "an Incus $1 named t3-sandbox exists that t3-sandbox didn't create; rename or delete it, then run up again" >&2
  exit 1
}
# Both checks before creating either, so a refusal leaves nothing behind.
acl_exists=$(incus network acl show t3-sandbox >/dev/null 2>&1 && echo yes || true)
net_exists=$(incus network show t3-sandbox >/dev/null 2>&1 && echo yes || true)
[[ -z $acl_exists ]] || ours network acl || refuse "network ACL"
[[ -z $net_exists ]] || ours network || refuse network
if [[ -n $acl_exists ]]; then
  incus network acl edit t3-sandbox <"$repo/host/acl.yaml"
else
  incus network acl create t3-sandbox <"$repo/host/acl.yaml"
fi
[[ -n $net_exists ]] ||
  incus network create t3-sandbox ipv4.address=auto ipv4.nat=true ipv6.address=none user.t3-sandbox=true
# Every run, so the bridge can't be left without its ACL.
incus network set t3-sandbox security.acls=t3-sandbox security.acls.default.egress.action=allow \
  security.acls.default.ingress.action=allow
incus profile show t3-sandbox >/dev/null 2>&1 || incus profile create t3-sandbox
limits() { bash "$repo/host/limits.sh" "$name" "${settings[@]}" sync; }
# Check an existing sandbox's limits before editing its profile.
if incus info "$name" >/dev/null 2>&1; then limits; fi
# 0.1.2 and older put the memory limit on this profile, which is shared by
# name, and the edit below removes it. So every instance still inheriting it,
# this sandbox or another one, first gets the same limit of its own.
cap=$(incus profile get t3-sandbox limits.memory)
if [[ -n $cap ]]; then
  # used_by lists /1.0/instances/NAME, with ?project=P outside the default,
  # and may list snapshots, which keep their own config. Standalone
  # assignments, so a failed query stops the script before the edit instead
  # of reading as no instances or no limit.
  users=$(incus profile show t3-sandbox | sed -n 's|.*/1\.0/instances/||p')
  for user in $users; do
    [[ $user != */snapshots/* ]] || continue
    inst=${user%%\?*} project=default
    [[ $user != *project=* ]] || project=${user##*project=}
    own=$(incus config get --project "$project" "$inst" limits.memory)
    [[ -n $own ]] || incus config set --project "$project" "$inst" limits.memory="$cap"
  done
fi
incus profile edit t3-sandbox <"$repo/host/profile.yaml"

if ! incus info "$name" >/dev/null 2>&1; then
  # Save the answers at creation, so a retry after a provisioning failure
  # still has them. Created stopped, so it starts with its limits.
  incus create "$image" "$name" --profile default --profile t3-sandbox "${overrides[@]}"
  limits
fi
# A NIC set on the sandbox itself overrides the profile's, and with it the
# bridge, ACL and port isolation. Not rewritten, as someone set it.
devices=$(incus config device show "$name")
if [[ $'\n'$devices == *$'\neth0:'* ]]; then
  echo "$name has its own eth0 device, which overrides the profile's network isolation." >&2
  echo "Remove it (incus config device remove $name eth0), then run up again." >&2
  exit 1
fi
# What nested VMs need. QEMU needs only kvm. Incus in the sandbox also needs
# vsock and vhost-vsock for its VM agent: it refuses to run VMs without
# /dev/vsock and fails to start one without /dev/vhost-vsock. vhost-net is
# left out: without it QEMU does networking in userspace, slower but working.
# security.nesting, which Incus inside also needs, is already on for Docker
# (profile.yaml). Incus hot-plugs them into a running sandbox. The names keep
# the vms- prefix from when VMs were optional, so older sandboxes keep theirs,
# and a device the user added themselves is never touched.
for dev in kvm vsock vhost-vsock; do
  [[ $'\n'$devices == *$'\nvms-'$dev:[[:space:]]* ]] && continue
  # 0666 until the sandbox next boots, when its udev rules make kvm and
  # vhost-vsock 0660 group kvm (provision.sh puts agent in it). Not required:
  # if the host loses the device (virtualization turned off in the firmware),
  # the sandbox still starts, and `up` says what's wrong.
  incus config device add "$name" "vms-$dev" unix-char source="/dev/$dev" path="/dev/$dev" mode=0666 required=false >/dev/null
done
# shellcheck source=host/render-nodes.sh
source "$repo/host/render-nodes.sh"
if ((${#render_nodes[@]})); then
  # Leave any configured device name or destination alone, including devices
  # inherited from profiles. Two devices at one path can clash on restart.
  occupied=$(incus list "$name" --format json | jq -r --arg name "$name" '
    .[] | select(.name == $name) | .expanded_devices | to_entries[] |
    .key, (.value | .path // (select(.type == "unix-char") | .source) // empty)')
  occupied=$'\n'$occupied$'\n'
  # Keep absent nodes registered as optional so Incus can hotplug them if
  # they return. A newly numbered node gets a device on the next up.
  for node in "${render_nodes[@]}"; do
    dev=vms-${node##*/}
    [[ $occupied == *$'\n'"$dev"$'\n'* || $occupied == *$'\n'"$node"$'\n'* ]] && continue
    incus config device add "$name" "$dev" unix-char source="$node" path="$node" mode=0666 required=false >/dev/null
  done
fi
# Re-provisioning a stopped sandbox needs it running.
# CSV status comes from the API untranslated; awk reads all input, so no SIGPIPE.
state=$(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }')
[[ $state == RUNNING ]] || incus start "$name"

dest=/usr/local/share/t3-sandbox
incus exec "$name" -- mkdir -p "$dest"
# Recursive, for the skill folders in sandbox/skills, which go first: the
# push adds to what's there, so a skill dropped from the repo would stay.
incus exec "$name" -- rm -rf "$dest/skills"
incus file push --recursive "$repo"/sandbox/* "$name$dest/"
# `incus exec` runs no profile script, so bash reads the agent's PATH from
# BASH_ENV (`incus exec --user`, `su agent -c`). See sandbox/path.sh.
incus config set "$name" environment.BASH_ENV "$dest/path.sh"
# The host's timezone, so the nightly update runs at night for you. Links
# rather than timedatectl, which needs D-Bus: minimal hosts lack it, and a
# just-launched sandbox hasn't started it yet. systemd notices the change.
tz=$(readlink /etc/localtime | sed -n 's|.*/zoneinfo/||p' || true)
incus exec "$name" -- ln -sf "/usr/share/zoneinfo/${tz:-Etc/UTC}" /etc/localtime
incus exec "$name" -- bash "$dest/provision.sh"
# The host's /dev/null prevents Incus config reads from hanging on an open
# pipe. A forced PTY gives the container its own stdin, so redirect it there
# too. Prompts get EOF while mise can redraw on the terminal.
user_exec_flags=()
if [[ -t 1 && -t 2 ]]; then user_exec_flags+=(--force-interactive); fi
incus exec "${user_exec_flags[@]}" "$name" -- su - agent -c "bash $dest/provision-user.sh $(printf %q "$agents") </dev/null"

# Under the agent's user manager, where T3 and its agents run with the groups
# it started with, so this holds after the sandbox restarts, not only for a
# fresh login. Opening each device read-write is what QEMU and Incus do
# first. doctor.sh runs the same check.
# shellcheck disable=SC2016 # expanded in the sandbox
kvm='id -nG | grep -qw kvm && for d in kvm vsock vhost-vsock; do [ -c /dev/$d ] && exec 3<>/dev/$d || exit 1; done'
if ! incus exec "$name" -- su - agent -c "systemd-run --user --wait --pipe --quiet sh -c $(printf %q "$kvm")"; then
  echo "T3's agents in $name can't use /dev/kvm and vsock; restarting it may help: incus restart $name" >&2
  exit 1
fi
if ((${#render_nodes[@]})) && ! render_nodes_work "$name"; then
  echo "T3's agents in $name can't open the host's GPU render nodes" >&2
  exit 1
fi
