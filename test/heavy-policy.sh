#!/usr/bin/env bash
set -euo pipefail

hostnamectl() { echo "$test_chassis"; }
systemd-detect-virt() { [[ $test_host == vm ]]; }
export -f hostnamectl systemd-detect-virt

policy() (
  unset AGENT_HEAVY_JOBS
  export test_chassis=$1 HEAVY_JOBS=$2 test_host=${4:-physical}
  assignment=$(host/heavy-policy.sh)
  if [[ -n $assignment ]]; then export "${assignment?}"; fi
  [[ ${AGENT_HEAVY_JOBS:-allow} == "$3" ]] || { echo "wrong policy for $*" >&2; exit 1; }
)

policy laptop auto deny
policy desktop auto allow
policy desktop deny deny
policy laptop allow allow
policy laptop auto allow vm
