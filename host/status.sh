#!/usr/bin/env bash
# Whether the sandbox runs and whether t3-sandbox has an update: a newer
# release on GitHub than the installed package, or an installed version that
# `up` hasn't applied yet. One place for both trays and doctor.
#
# Usage: status.sh NAME VERSION          (t3-sandbox _status, for the trays:
#                                        NAME=value lines, below)
#        status.sh NAME VERSION doctor   (doctor's info lines)
#
# VERSION is the installed one. `up` records the version it applied on the
# instance, under the key below.
set -uo pipefail # no -e: a failed probe leaves its value empty
# incus reads YAML config from a non-terminal stdin, so a caller's open pipe
# would stall it.
exec </dev/null

name=${1:?usage: status.sh NAME VERSION [doctor]}
installed=${2:?usage: status.sh NAME VERSION [doctor]}
mode=${3-}
key=user.t3-sandbox.version
here=$(dirname "$0")
cache=${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}/t3-sandbox/latest-release

# Whether version $1 is newer than $2.
newer() { [[ -n $1 && $1 != "$2" && $(printf '%s\n' "$1" "$2" | sort -V | tail -1) == "$1" ]]; }

# The newest release, from where GitHub's /releases/latest page redirects:
# no API rate limit and no jq. Empty when GitHub can't be reached.
fetch_latest() {
  local url
  url=$(curl --disable -fsS -o /dev/null -w '%{redirect_url}' --max-time 10 \
    https://github.com/abdulrahman-aj/t3-sandbox/releases/latest 2>/dev/null) || return 0
  url=${url##*/tag/v}
  [[ $url =~ ^[0-9]+(\.[0-9]+)*$ ]] && echo "$url"
}

# Doctor asks GitHub each time and says nothing when it can't. The trays
# poll every minute, so they reuse an answer for 6 hours, retry a failed
# check after one, and meanwhile keep the last answer.
latest() {
  local v ttl=360
  [[ -s $cache ]] || ttl=60
  if [[ $mode != doctor && -n $(find "$cache" -mmin "-$ttl" 2>/dev/null) ]]; then
    cat "$cache"
    return
  fi
  mkdir -p "$(dirname "$cache")" 2>/dev/null
  v=$(fetch_latest)
  if [[ -n $v ]]; then echo "$v" >"$cache"; else touch -d "$((ttl - 60)) minutes ago" "$cache"; fi 2>/dev/null
  if [[ -n $v ]]; then echo "$v"; elif [[ $mode != doctor ]]; then cat "$cache" 2>/dev/null; fi
}

state=$(incus list --format csv --columns ns 2>/dev/null | awk -F, -v n="$name" '$1 == n { print $2 }')
applied=
[[ -n $state ]] && applied=$(incus config get "$name" "$key" 2>/dev/null)
latest=$(latest)

if [[ $mode == doctor ]]; then
  # Fixes repeat a non-default name, as doctor's own do.
  fix=${T3_SANDBOX_NAME:+T3_SANDBOX_NAME=$(printf %q "$T3_SANDBOX_NAME") }
  if newer "$latest" "$installed"; then
    upgrade=$(bash "$here/upgrade.sh" command) || upgrade='update t3-sandbox'
    # The Windows install command runs up itself.
    [[ $upgrade == *install.ps1* ]] || upgrade+=", then ${fix}t3-sandbox up"
    echo "info  t3-sandbox $latest is out; this host has $installed  ->  $upgrade"
  fi
  if [[ -n $state && $installed != "$applied" ]]; then
    echo "info  t3-sandbox $installed is installed, but $name was last set up by ${applied:-an older version}  ->  ${fix}t3-sandbox up"
  fi
  exit 0
fi

# release beats up: the release's Update runs up too. Any other version on
# the sandbox needs up, an older or a newer one (a rollback), or none, as
# from a version before this key.
update=
if newer "$latest" "$installed"; then
  update=release
elif [[ -n $state && $installed != "$applied" ]]; then
  update=up
fi
url=
if [[ $state == RUNNING ]]; then
  # shellcheck disable=SC2016 # expanded by the sandbox's shell; jq is there
  dns=$(incus exec "$name" -- sh -c 'tailscale status --json | jq -r ".Self.DNSName // empty"' 2>/dev/null)
  [[ -n $dns ]] && url=https://${dns%.}/
fi
printf '%s\n' "state=${state:-missing}" "installed=$installed" "applied=$applied" "latest=$latest" \
  "update=$update" "url=$url"
