#!/usr/bin/env bash
# Install t3-sandbox from the published repos, the way README.md tells users
# to, in a throwaway container. Checks a release end to end: signatures,
# repo metadata and package dependencies.
# Usage: test/repo-install.sh IMAGE VERSION, such as images:debian/13 0.1.0.
# VERSION is the release the repos must now serve: an install of an older
# one means its rollout failed.
set -euo pipefail

image=${1:?usage: repo-install.sh IMAGE VERSION}
version=${2:?usage: repo-install.sh IMAGE VERSION}
ct=t3s-repo-$(tr -c 'a-z0-9\n' - <<<"${image#*:}")
url=https://abdulrahman-aj.github.io/t3-sandbox
fpr=AA04A3F0011865CE282DDA47C274B759F6281702

incus launch "$image" "$ct" --ephemeral
trap 'incus stop "$ct" >/dev/null 2>&1 || true' EXIT
in_ct() { incus exec "$ct" -- sh -c "$1"; }
timeout 120 sh -c "until incus exec $ct -- getent hosts github.com >/dev/null 2>&1; do sleep 2; done"
# Boot services must finish first: Arch's pacman-init.service sets up the
# same keyring that pacman-key below adds to. Degraded counts as booted.
incus exec "$ct" -- timeout 300 systemctl is-system-running --wait || true

# The README's commands, minus sudo (root here), plus curl where images lack it.
case $image in
  *debian* | *ubuntu*)
    in_ct "apt-get update -q && apt-get install -yq curl ca-certificates"
    in_ct "curl -fsSLo /etc/apt/keyrings/t3-sandbox.asc $url/key.asc"
    in_ct "echo 'deb [signed-by=/etc/apt/keyrings/t3-sandbox.asc] $url/deb ./' >/etc/apt/sources.list.d/t3-sandbox.list"
    in_ct "apt-get update && apt-get install -y t3-sandbox" ;;
  *fedora*)
    in_ct "curl -fsSLo /etc/yum.repos.d/t3-sandbox.repo $url/rpm/t3-sandbox.repo"
    # -y also accepts the key prompt the README tells users to expect.
    in_ct "dnf install -y t3-sandbox" ;;
  *arch*)
    # The image's kernel.org mirrors stall at times; Arch's geo mirror first.
    # shellcheck disable=SC2016 # pacman's variables
    in_ct 'printf "Server = %s\n" "https://geo.mirror.pkgbuild.com/\$repo/os/\$arch" | cat - /etc/pacman.d/mirrorlist >/tmp/m && mv /tmp/m /etc/pacman.d/mirrorlist'
    in_ct "pacman-key --init && pacman-key --populate archlinux"
    in_ct "curl -fsSL $url/key.asc | pacman-key --add -"
    in_ct "pacman-key --lsign-key $fpr"
    in_ct "printf '\n[t3-sandbox]\nServer = https://github.com/abdulrahman-aj/t3-sandbox/releases/latest/download\n' >>/etc/pacman.conf"
    in_ct "pacman -Syu --noconfirm t3-sandbox" ;;
  *) echo "no repo for $image" >&2; exit 1 ;;
esac
got=$(incus exec "$ct" -- t3-sandbox version)
[[ $got == "t3-sandbox $version" ]] || { echo "installed $got, expected $version" >&2; exit 1; }
echo "PASS $image $got"
