#!/usr/bin/env bash
# Create the sandbox container if missing, then (re)run provisioning.
# Re-running updates the profile and provisioning on an existing sandbox.
set -euo pipefail
# Nothing here reads input, but incus profile create and launch read YAML
# config from a non-terminal stdin, so an agent's open pipe would stall them.
exec </dev/null

name=${1:?usage: create.sh NAME IMAGE [MEMORY CPUS PRIORITY [AGENTS]]}
image=${2:?usage: create.sh NAME IMAGE [MEMORY CPUS PRIORITY [AGENTS]]}
repo=$(cd "$(dirname "$0")/.." && pwd)
settings=("${3-}" "${4-}" "${5-}")
agents=${6-}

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
# Before the profile edit, so an invalid setting stops `up` before it changes
# anything.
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
  # Created stopped, so it starts with its limits.
  incus create "$image" "$name" --profile default --profile t3-sandbox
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
incus exec "$name" -- su - agent -c "bash $dest/provision-user.sh $(printf %q "$agents")"
