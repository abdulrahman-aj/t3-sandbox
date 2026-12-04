#!/usr/bin/env bash
# Upgrade this host's packages, t3-sandbox among them, then apply the new
# version with `t3-sandbox up`. The Linux tray's Update runs it in a terminal,
# where the package manager can ask for sudo.
#
# Usage: upgrade.sh command          (print the upgrade, for doctor's fix)
#        upgrade.sh run T3_SANDBOX   (upgrade, then run T3_SANDBOX up)
set -euo pipefail

# Whether a package installed this copy of t3-sandbox.
packaged() {
  local self
  self=$(readlink -f "$0")
  { dpkg-query -S "$self" || rpm -qf "$self" || pacman -Qqo "$self"; } >/dev/null 2>&1
}

# The whole system, not t3-sandbox alone: Arch supports no partial upgrades,
# and it's what each distro's users run anyway. WSL and NixOS have no tray,
# so only doctor shows theirs.
upgrade_command() {
  if [[ $(uname -r) == *[Mm]icrosoft* ]]; then
    echo 'in PowerShell, irm https://abdulrahman-aj.github.io/t3-sandbox/install.ps1 | iex'
    return
  fi
  # shellcheck source=/dev/null # the host's
  . /etc/os-release
  # A checkout, or a copy that `make install` made, which no package owns,
  # doesn't change with the system's packages. A checkout runs its own
  # files; a copy needs installing again, to the PREFIX it went to.
  if [[ $ID != nixos ]] && ! packaged; then
    local self prefix
    self=$(readlink -f "$0")
    prefix=${self%/share/t3-sandbox/host/upgrade.sh}
    if [[ $prefix == "$self" ]]; then echo 'in your t3-sandbox checkout, git pull'
    elif [[ $prefix == "${HOME-}/.local" ]]; then echo 'in your t3-sandbox checkout, git pull && make install'
    else echo "in your t3-sandbox checkout, git pull && make install PREFIX=$(printf %q "$prefix")"; fi
    return
  fi
  case " $ID ${ID_LIKE:-} " in
    *" arch "*) echo 'sudo pacman -Syu' ;;
    *" debian "* | *" ubuntu "*) echo 'sudo apt update && sudo apt upgrade' ;;
    *" fedora "*) echo 'sudo dnf upgrade' ;;
    *" nixos "*) echo 'update the t3-sandbox flake input and rebuild' ;;
    *) return 1 ;;
  esac
}

case ${1-} in
  command) upgrade_command ;;
  run)
    t3_sandbox=${2:?usage: upgrade.sh run T3_SANDBOX}
    cmd=$(upgrade_command) || cmd='update t3-sandbox'
    [[ $cmd == sudo* ]] || { echo "$cmd, then run t3-sandbox up" >&2; exit 1; }
    echo "+ $cmd"
    bash -c "$cmd"
    # As in host/setup.sh: an upgrade that removed the running kernel's
    # modules (Arch does) leaves Incus unable to load them, so up would fail.
    if [[ ! -d /usr/lib/modules/$(uname -r) ]]; then
      echo "The upgrade brought a new kernel: reboot, then run t3-sandbox up (or click Update)." >&2
      exit 1
    fi
    echo "+ t3-sandbox up"
    "$t3_sandbox" up --no-prompt
    ;;
  *)
    echo "usage: upgrade.sh command | run T3_SANDBOX" >&2
    exit 2
    ;;
esac
