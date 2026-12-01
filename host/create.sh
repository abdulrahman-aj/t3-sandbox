#!/usr/bin/env bash
# Create the sandbox container if missing, then (re)run provisioning.
# Re-running updates the profile and provisioning on an existing sandbox.
set -euo pipefail

name=${1:?usage: create.sh NAME IMAGE}
image=${2:?usage: create.sh NAME IMAGE}
repo=$(cd "$(dirname "$0")/.." && pwd)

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
incus profile edit t3-sandbox <"$repo/host/profile.yaml"

if ! incus info "$name" >/dev/null 2>&1; then
  incus launch "$image" "$name" --profile default --profile t3-sandbox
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
incus file push "$repo"/sandbox/* "$name$dest/"
# The host's timezone, so the nightly update runs at night for you. Links
# rather than timedatectl, which needs D-Bus: minimal hosts lack it, and a
# just-launched sandbox hasn't started it yet. systemd notices the change.
tz=$(readlink /etc/localtime | sed -n 's|.*/zoneinfo/||p' || true)
incus exec "$name" -- ln -sf "/usr/share/zoneinfo/${tz:-Etc/UTC}" /etc/localtime
incus exec "$name" -- bash "$dest/provision.sh"
incus exec "$name" -- su - agent -c "bash $dest/provision-user.sh"
