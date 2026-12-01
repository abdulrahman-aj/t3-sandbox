#!/usr/bin/env bash
# TEMPORARY diagnostics for the toolbox PR; removed before review.
# shellcheck disable=SC2016
name=$1
x() { echo "== $*"; incus exec "$name" -- "$@" 2>&1; }
a() { echo "== agent: $1"; incus exec "$name" -- su - agent -c "$1" 2>&1; }
x update-alternatives --display awk
x sh -c 'sudo --version | head -2; ls -l /usr/bin/sudo /etc/alternatives/sudo 2>&1'
x sh -c 'head -12 /etc/bash.bashrc; ls /etc/profile.d; cat /etc/profile.d/nix.sh 2>/dev/null | head'
x sh -c 'cat /etc/nix/nix.conf; echo ---; cat /etc/nix/nix.custom.conf; systemctl list-units "*nix*" --no-pager'
x git config --system --list
x sh -c 'git config --system --get-all filter.lfs.clean | wc -l'
uid=$(incus exec "$name" -- id -u agent)
echo "== exec --user env"; incus exec --user "$uid" "$name" -- env
echo "== root exec bash -c PATH"; incus exec "$name" -- bash -c 'echo HOME=$HOME PATH=$PATH'
echo "== root su - PATH"; incus exec "$name" -- su - -c 'echo PATH=$PATH'
a 'echo PATH=$PATH; systemctl --user show-environment | grep ^PATH'
a 'cat ~/.profile | tail -5; tail -3 ~/.bashrc; cat ~/.config/mise/config.toml'
a 'sudo sh -c "echo sudo PATH=\$PATH"'
a 'nix store info; nix config show trusted-users'
echo "== debconf negative control (expect 124)"
incus exec "$name" -- su - agent -c "cd \$(mktemp -d) && printf '%s\n' '#!/bin/sh' '. /usr/share/debconf/confmodule' 'db_fset tzdata/Areas seen false' 'db_input critical tzdata/Areas || true' 'db_go' >ask && chmod +x ask && TERM=xterm timeout 60 script -qec \"sudo env DEBIAN_FRONTEND=dialog \$PWD/ask\" /dev/null < <(sleep 90 2>/dev/null) >/dev/null 2>&1; echo rc=\$?"
echo "== exec --user bash -c PATH (after fix)"; incus exec --user "$(incus exec "$name" -- id -u agent)" "$name" -- bash -c 'echo HOME=$HOME PATH=$PATH'
a 'bwrap --ro-bind / / --dev /dev true; echo bwrap rc=$?'
a 'strace -o /dev/null true; echo strace rc=$?'
echo "== disk"
x sh -c 'apt-get remove --auto-remove --assume-no file gawk zstd zip rsync sqlite3 poppler-utils git-lfs lsof strace psmisc wget gnupg bubblewrap docker-compose-v2 | tail -15'
a 'du -sh ~/.local/share/mise/installs/uv ~/.local/share/mise/installs/yq; mise ls'
x df -h /
