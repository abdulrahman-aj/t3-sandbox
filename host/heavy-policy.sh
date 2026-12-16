#!/usr/bin/env bash
# Run after systemd's 30-systemd-environment-d-generator so environment.d
# can override the hardware default with HEAVY_JOBS.
set -euo pipefail

case ${HEAVY_JOBS-auto} in
  auto)
    if systemd-detect-virt --quiet; then exit 0; fi
    # shellcheck source=host/worker.sh
    source "$(dirname "$(readlink -f "$0")")/worker.sh"
    portable_chassis || exit 0
    ;;
  deny) ;;
  allow) echo AGENT_HEAVY_JOBS=allow; exit 0 ;;
  *) echo 'heavy: HEAVY_JOBS must be auto, deny or allow' >&2; exit 2 ;;
esac
echo AGENT_HEAVY_JOBS=deny
