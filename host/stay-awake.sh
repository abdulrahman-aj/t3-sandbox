#!/usr/bin/env bash
# Keep the host from sleeping when idle while the sandbox runs, so it stays
# reachable. Manual sleep (menu, lid, power button) still works: this holds
# only a logind idle inhibitor, which desktops and logind's IdleAction check
# before they suspend an idle machine.
#
# Usage: stay-awake.sh check [1|0]     (for `t3-sandbox up`, before it changes anything)
#        stay-awake.sh set NAME [1|0]  (for `t3-sandbox up`: T3_SANDBOX_STAY_AWAKE)
#        stay-awake.sh watch           (for t3-sandbox-stay-awake.service)
#
# The setting lives on the instance, so the system service, which runs as
# root and can't read the user's config, needs no other state. As root,
# logind lets it inhibit without polkit or a login session, which a host
# that boots straight into the sandbox doesn't have.
set -euo pipefail
# incus reads YAML config from a non-terminal stdin, so an agent's open pipe
# would stall it.
exec </dev/null

key=user.t3-sandbox.stay-awake
# Polled, not event-driven: a stopped sandbox frees the host within this
# many seconds, a started one holds it as soon, and both are far below any
# idle-sleep timer. Polling also survives Incus restarting.
# T3_SANDBOX_STAY_AWAKE_POLL is for the CI test (test/host-setup.sh), which
# would otherwise spend minutes waiting on this interval.
every=${T3_SANDBOX_STAY_AWAKE_POLL:-30}

# Whether a sandbox that wants this is running. awk reads all input, so no
# SIGPIPE; a failed query reads as no.
running() {
  incus list --format csv --columns "s,$key" 2>/dev/null |
    awk -F, '$1 == "RUNNING" && $2 == "true" { found = 1 } END { exit !found }'
}

# The instance key's value for a setting, or an error.
value() {
  case $1 in
    '' | 1) echo true ;;
    0) echo false ;;
    *) echo "T3_SANDBOX_STAY_AWAKE=$1: expected 1 or 0" >&2; return 1 ;;
  esac
}

case ${1-} in
  check) value "${2-}" >/dev/null ;;
  set)
    name=${2:?usage: stay-awake.sh set NAME [1|0]}
    on=$(value "${3-}")
    incus config set "$name" "$key=$on"
    ;;
  watch)
    # The inhibitor lasts as long as the process systemd-inhibit runs, which
    # is this script polling until no such sandbox runs.
    while :; do
      if running; then
        # || true: without logind, try again next round rather than stop.
        systemd-inhibit --what=idle --mode=block --who=t3-sandbox \
          --why="Keeps a running sandbox reachable; T3_SANDBOX_STAY_AWAKE=0 turns this off" \
          bash "$0" hold || true
      fi
      sleep "$every"
    done
    ;;
  hold) while running; do sleep "$every"; done ;;
  *)
    echo "usage: stay-awake.sh check [1|0] | set NAME [1|0] | watch" >&2
    exit 2
    ;;
esac
