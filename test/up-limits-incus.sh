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
  'config get') if [[ -f $T3_TEST_INCUS_STATE/config/$4 ]]; then cat "$T3_TEST_INCUS_STATE/config/$4"; fi ;;
  'network create' | 'network set' | 'profile show' | 'profile get' | 'profile edit') ;;
  'config device' | 'start test-sandbox' | 'exec test-sandbox' | 'exec --force-interactive' | 'file push') ;;
  *) echo "Unexpected fake Incus request: $*" >&2; exit 2 ;;
esac
