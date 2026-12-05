#!/usr/bin/env bash
# One stopped instance with local config, for up-limits.sh.
set -euo pipefail
: "${T3_TEST_INCUS_STATE:?}"
: >"$T3_TEST_INCUS_STATE/incus-called"
case "$1 $2" in
  'info test-sandbox') [[ -f $T3_TEST_INCUS_STATE/instance ]] ;;
  'network show') [[ $3 == incusbr0 ]] ;;
  'network acl') [[ $3 != get ]] || echo true ;;
  'create images:test')
    [[ ! -f $T3_TEST_INCUS_STATE/instance ]]
    : >"$T3_TEST_INCUS_STATE/instance"
    shift 3
    while (($#)); do
      if [[ $1 == --config ]]; then printf '%s\n' "${2#*=}" >"$T3_TEST_INCUS_STATE/config/${2%%=*}"; fi
      shift 2
    done
    ;;
  'list --format') echo test-sandbox,STOPPED ;;
  'config show')
    for file in "$T3_TEST_INCUS_STATE/config/"*; do
      [[ -f $file ]] || continue
      read -r value <"$file"
      printf '  %s: %s\n' "${file##*/}" "$value"
    done
    ;;
  'config set')
    for entry in "${@:4}"; do
      if [[ $entry == *=* ]]; then printf '%s\n' "${entry#*=}" >"$T3_TEST_INCUS_STATE/config/${entry%%=*}"; fi
    done
    ;;
  'config unset') rm -f "$T3_TEST_INCUS_STATE/config/$4" ;;
  'config get') if [[ -f $T3_TEST_INCUS_STATE/config/$4 ]]; then cat "$T3_TEST_INCUS_STATE/config/$4"; fi ;;
  'exec test-sandbox')
    case $4 in
      su)
        # Drain the token pipe like gh does, so the producer can't get SIGPIPE.
        if [[ ${8-} == *--with-token* ]]; then cat >/dev/null; fi
        ;;
      sh)
        status=$(jq -cn --arg tags "$(cat "$T3_TEST_INCUS_STATE/tags")" \
          '{BackendState:"Running",Self:{DNSName:"test.example.ts.net.",Tags:($tags | split(","))}}')
        jq "${@:8}" <<<"$status"
        ;;
      tailscale)
        # A keyed device's advertised tags can differ from the tags in its netmap.
        for arg in "${@:6}"; do
          case $arg in
            --advertise-tags=*) printf '%s' "${arg#*=}" >"$T3_TEST_INCUS_STATE/requested-tags" ;;
            --force-reauth) exit 1 ;;
          esac
        done
        ;;
    esac
    ;;
  'network create' | 'network set' | 'profile show' | 'profile get' | 'profile edit') ;;
  'config device' | 'start test-sandbox' | 'exec --force-interactive' | 'file push') ;;
  *) echo "Unexpected fake Incus request: $*" >&2; exit 2 ;;
esac
