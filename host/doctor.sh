#!/usr/bin/env bash
# Check that the sandbox works end to end, from this host's point of view.
# Prints every check with a fix for each failure; exits 1 if any failed.
set -uo pipefail # no -e: a failed check must not hide the ones after it

name=${1:?usage: doctor.sh NAME}
as_agent() { incus exec "$name" -- su - agent -c "$1"; }
# Under the agent's user manager, as T3 and its agents run: unlike a fresh
# login, it keeps the groups it started with.
# shellcheck disable=SC2329 # run by check
as_service() { as_agent "systemd-run --user --wait --pipe --quiet sh -c $(printf %q "$1")"; }
# Fixes repeat a non-default name, so following them acts on this sandbox.
fix=${T3_SANDBOX_NAME:+T3_SANDBOX_NAME=$(printf %q "$T3_SANDBOX_NAME") }

failed=0
check() {
  local label=$1 fix=$2
  shift 2
  if "$@" >/dev/null 2>&1; then
    echo "ok    $label"
  else
    echo "FAIL  $label  ->  $fix"
    failed=1
  fi
}

state=$(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }')
if [[ $state != RUNNING ]]; then
  echo "FAIL  $name is running (state: ${state:-missing})  ->  ${fix}t3-sandbox up"
  exit 1
fi
echo "ok    $name is running"

check "Tailscale is connected" "${fix}t3-sandbox up" \
  as_agent 'tailscale status --json | jq -e ".BackendState == \"Running\""'
check "T3 service is running" "${fix}t3-sandbox up" \
  as_agent 'systemctl --user is-active --quiet t3code.service'
# Fetched from this host over the tailnet: the same path a linked T3 takes.
# Retries because Serve answers 502 while T3 is still starting, as it is right
# after `t3-sandbox update` or `t3-sandbox up` restarts it.
dns=$(as_agent 'tailscale status --json | jq -r .Self.DNSName' 2>/dev/null)
url=https://${dns%.}/
check "T3 answers at $url" "${fix}t3-sandbox up" curl -fsS -o /dev/null --max-time 5 --retry 30 --retry-delay 1 --retry-all-errors --retry-max-time 60 "$url"
# Two days, so one missed night (host off) doesn't fail it.
check "Updated in the last two days" "${fix}t3-sandbox update" \
  incus exec "$name" -- sh -c 'find /var/lib/t3-sandbox-updated -mmin -2880 2>/dev/null | grep -q .'
# Opening each device read-write is what QEMU and Incus do first, and fails if
# the node is missing or the container's device rules deny it.
if [[ ${T3_SANDBOX_VMS:-} == 1 ]]; then
  # shellcheck disable=SC2016 # expanded in the sandbox
  check "VMs are on: KVM and vsock work for T3's agents" \
    "${fix}T3_SANDBOX_VMS=1 t3-sandbox up, then incus restart $(printf %q "$name")" \
    as_service 'for d in kvm vsock vhost-vsock; do [ -c /dev/$d ] && exec 3<>/dev/$d || exit 1; done'
else
  check "VMs are off: no KVM in the sandbox" "${fix}T3_SANDBOX_VMS= t3-sandbox up" \
    incus exec "$name" -- sh -c '[ ! -e /dev/kvm ] && [ ! -e /dev/vsock ] && [ ! -e /dev/vhost-vsock ]'
fi
# Retries because the service polls: a sandbox that just started waits up to
# 30 seconds. WHO and WHAT are the first and sixth columns.
# shellcheck disable=SC2329 # run by check
inhibited() {
  local _
  for _ in $(seq 35); do
    systemd-inhibit --list --no-legend --no-pager |
      awk '$1 == "t3-sandbox" && $6 == "idle" { found = 1 } END { exit !found }' && return
    sleep 1
  done
  return 1
}
if [[ ${T3_SANDBOX_STAY_AWAKE:-} != 0 ]]; then
  check "The host doesn't sleep when idle" "${fix}t3-sandbox up, then systemctl status t3-sandbox-stay-awake" inhibited
fi
check "GitHub is signed in" "${fix}t3-sandbox up" as_agent 'gh auth status'
check "Claude is signed in" "${fix}t3-sandbox up" as_agent 'claude auth status'
check "Codex is signed in" "${fix}t3-sandbox up" as_agent 'codex login status'
check "OpenCode Go is signed in" "${fix}t3-sandbox up" as_agent 'opencode auth list | grep -q "OpenCode Go"'
# agy's login lives in a profile private to T3, so only T3 knows; this reads the
# provider status T3 last cached. Internal file: if T3 moves it, this fails.
check "Antigravity is signed in (T3's last check)" "T3: $name Settings -> Providers -> Antigravity" \
  as_agent 'jq -e ".auth.status == \"authenticated\"" ~/.t3/caches/antigravity.json'

echo
bash "$(dirname "$0")/limits.sh" "$name" "${T3_SANDBOX_MEMORY:-}" "${T3_SANDBOX_CPUS:-}" "${T3_SANDBOX_CPU_PRIORITY:-}" cli ||
  failed=1

exit $failed
