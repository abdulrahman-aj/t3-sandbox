#!/usr/bin/env bash
# Undo host/setup.sh: remove Incus. Run as root after destroying the sandbox.
# Refuses unless Incus holds only what this setup creates (one project and
# pool, its networks and ACL, and images it downloaded and cached), so it
# never deletes user data.
set -euo pipefail
# Incus translates its output; the checks below match English.
export LC_ALL=C

refuse() { echo "refusing to uninstall: $1" >&2; exit 1; }

# Standalone assignments so a failed query aborts instead of reading as empty.
instances=$(incus list --all-projects --format csv --columns n)
projects=$(incus project list --format csv --columns n)
pools=$(incus storage list --format csv --columns n)
volumes=$(incus storage volume list default --all-projects --format csv --columns t)
images=$(incus image list --all-projects --format csv --columns f)
networks=$(incus network list --format csv --columns nm)
# Names only; Incus 6.0's acl list has no --columns. awk reads all input, so no SIGPIPE.
acls=$(incus network acl list --format csv | awk -F, '{ print $1 }')
# create.sh's bridge and ACL carry this mark; same-named ones without it aren't ours.
ours() { [[ $(incus "$@" get t3-sandbox user.t3-sandbox 2>/dev/null) == true ]]; }

[[ -z $instances ]] || refuse "instances remain (t3-sandbox destroy)"
[[ $projects == "default (current)" ]] || refuse "other Incus projects exist"
[[ $pools == default ]] || refuse "other storage pools exist"
# Purging the package deletes all of Incus's data, so anything else would go too.
while IFS=, read -r network managed; do
  [[ $managed != YES || $network == incusbr0 ]] || { [[ $network == t3-sandbox ]] && ours network; } ||
    refuse "other Incus networks exist"
done <<<"$networks"
for acl in $acls; do
  { [[ $acl == t3-sandbox ]] && ours network acl; } || refuse "other network ACLs exist"
done
# A plain loop: grep pipelines can pass this check on SIGPIPE under pipefail.
while read -r type; do
  [[ -z $type || $type == image ]] || refuse "non-image storage volumes exist"
done <<<"$volumes"
for image in $images; do
  incus image info "$image" | grep -qx 'Cached: yes' || refuse "image $image wasn't downloaded by Incus"
done

read -rp "Remove Incus, its cached images, storage pool and network from this host? [y/N] " answer
[[ $answer == [yY] ]] || exit 1

for image in $images; do incus image delete "$image"; done
incus profile device remove default root
incus profile device remove default eth0
incus storage delete default
incus network delete incusbr0
# create.sh's, in this order: the profile uses the bridge, which uses the ACL.
if incus profile show t3-sandbox >/dev/null 2>&1; then incus profile delete t3-sandbox; fi
if ours network; then incus network delete t3-sandbox; fi
if ours network acl; then incus network acl delete t3-sandbox; fi

# shellcheck source=/dev/null # the host's, not this repo's
. /etc/os-release
# NixOS manages Incus's units and package itself.
if [[ $ID == nixos ]]; then
  echo "Now disable t3-sandbox in your NixOS config and rebuild."
  exit 0
fi
systemctl disable --now incus.service incus.socket
# Removing Incus also removes the t3-sandbox package, which depends on it;
# apt and dnf do that themselves.
case " $ID ${ID_LIKE:-} " in
  *" arch "*)
    pkgs=(incus)
    pacman -Q t3-sandbox >/dev/null 2>&1 && pkgs+=(t3-sandbox)
    pacman -Rns --noconfirm "${pkgs[@]}" ;;
  # No autoremove: it would also take packages orphaned before this.
  *" debian "* | *" ubuntu "*) apt-get purge -y incus-base ;;
  *" fedora "*) dnf remove -y incus ;;
esac
# The root entries in /etc/subuid and /etc/subgid stay: setup keeps them if
# they already existed, so other user-namespace tools may rely on them, and
# without Incus they grant nothing.
