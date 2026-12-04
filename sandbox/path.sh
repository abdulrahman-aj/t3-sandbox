# shellcheck shell=sh
# The agent's PATH and T3_SANDBOX, defined once for every way into the
# sandbox: login and interactive shells (~/.profile and ~/.bashrc, from
# provision-user.sh), the systemd user manager and so T3
# (path-env-generator.sh), and `incus exec` (BASH_ENV, from host/create.sh). Sourced by sh and bash, often on top of a
# PATH that already has these entries or that other scripts prepend to again
# (Ubuntu's ~/.profile, Nix's profile script), so it also drops repeats.
# Relative to HOME, so root gets its own directories, not the agent's.
# `incus exec --user` leaves HOME empty; mise needs it too.
if [ -z "${HOME:-}" ]; then
  HOME=$(getent passwd "$(id -u)" | cut -d: -f6)
  export HOME
fi
for t3s_dir in /nix/var/nix/profiles/default/bin "$HOME/.nix-profile/bin" \
  "$HOME/.local/share/mise/shims" "$HOME/.local/bin"; do
  PATH=$t3s_dir:$PATH
done
# Keeps each entry's first occurrence and drops empty ones, which would mean
# the current directory.
t3s_rest=$PATH:
t3s_path=
while [ -n "$t3s_rest" ]; do
  t3s_dir=${t3s_rest%%:*}
  t3s_rest=${t3s_rest#*:}
  if [ -n "$t3s_dir" ]; then
    case :$t3s_path: in
      *:"$t3s_dir":*) ;;
      *) t3s_path=${t3s_path:+$t3s_path:}$t3s_dir ;;
    esac
  fi
done
export PATH="$t3s_path"
unset t3s_dir t3s_rest t3s_path
# Tells tools they run in a t3-sandbox, such as a build that should run only
# in one. A variable rather than a file to look for, so a container or VM the
# agent starts here doesn't inherit it by accident.
export T3_SANDBOX=1
