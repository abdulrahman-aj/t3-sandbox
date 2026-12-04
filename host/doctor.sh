#!/usr/bin/env bash
# Check that the sandbox works end to end, from this host's point of view.
# Prints every check with a fix for each failure; exits 1 if any failed.
set -uo pipefail # no -e: a failed check must not hide the ones after it

name=${1:?usage: doctor.sh NAME AGENTS VERSION}
agents=${2:?usage: doctor.sh NAME AGENTS VERSION}
version=${3:?usage: doctor.sh NAME AGENTS VERSION}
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

# For information, never a failure: a newer release, or one installed and
# not yet applied. First, since it holds for a stopped sandbox too.
bash "$(dirname "$0")/status.sh" "$name" "$version" doctor

state=$(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }')
if [[ $state != RUNNING ]]; then
  echo "FAIL  $name is running (state: ${state:-missing})  ->  ${fix}t3-sandbox up"
  exit 1
fi
echo "ok    $name is running"

check "Tailscale is connected" "${fix}t3-sandbox up" \
  as_agent 'tailscale status --json | jq -e ".BackendState == \"Running\""'
check "Tailscale device is tagged tag:t3-sandbox" "${fix}t3-sandbox up" \
  as_agent 'tailscale status --json | jq -e ".Self.Tags // [] | index(\"tag:t3-sandbox\")"'
# Run where the outbound probes start. Print allowed mesh reachability
# separately so it doesn't obscure a failed isolation check.
out=$(as_agent 'bash /usr/local/share/t3-sandbox/isolated.sh' 2>&1)
status=$?
while IFS= read -r line; do
  [[ $line != 'info  '* ]] || echo "$line"
done <<<"$out"
out=$(sed '/^info  /d' <<<"$out")
case $status in
  0) echo "ok    $name opened no SSH to online tailnet devices or HTTPS to personal devices (smoke check)" ;;
  1) echo "FAIL  $name reached your other tailnet devices (${out//$'\n'/; })  ->  see $(dirname "$0")/tailnet-policy.md"
     failed=1 ;;
  *) echo "FAIL  isolation check couldn't tell in $name (${out//$'\n'/; })  ->  ${fix}t3-sandbox up"
     failed=1 ;;
esac
check "T3 service is running" "${fix}t3-sandbox up" \
  as_agent 'systemctl --user is-active --quiet t3code.service'
# Fetched over the tailnet: the same path a linked T3 takes. Retries because
# Serve answers 502 while T3 is still starting, as it is right after
# `t3-sandbox update` or `t3-sandbox up` restarts it.
dns=$(as_agent 'tailscale status --json | jq -r .Self.DNSName' 2>/dev/null)
url=https://${dns%.}/
fetch=(curl --disable --noproxy '*' -fsS -o /dev/null --max-time 5 --retry 30 --retry-delay 1 --retry-all-errors --retry-max-time 60 "$url")
check "T3 answers at $url from inside $name" "${fix}t3-sandbox up" as_agent "$(printf '%q ' "${fetch[@]}")"
if tailscale status >/dev/null 2>&1; then
  if "${fetch[@]}" >/dev/null 2>&1; then
    echo "ok    This host can reach $url over the tailnet"
  else
    echo "FAIL  $(bash "$(dirname "$0")/tailnet-inbound.sh" "$url")  ->  see $(dirname "$0")/tailnet-policy.md"
    failed=1
  fi
else
  echo "info  This host isn't on the tailnet, so doctor couldn't check that your devices reach $url"
fi
# Two days, so one missed night (host off) doesn't fail it.
check "Updated in the last two days" "${fix}t3-sandbox update" \
  incus exec "$name" -- sh -c 'find /var/lib/t3-sandbox-updated -mmin -2880 2>/dev/null | grep -q .'
# Under the agent's user manager, as T3's agents run, and with the group that
# the sandbox's boot gives the devices (host/create.sh runs the same check).
# shellcheck disable=SC2016 # expanded in the sandbox
check "KVM and vsock work for T3's agents" "${fix}t3-sandbox up" \
  as_service 'id -nG | grep -qw kvm && for d in kvm vsock vhost-vsock; do [ -c /dev/$d ] && exec 3<>/dev/$d || exit 1; done'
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
  # On WSL, logind's inhibitor can't keep Windows awake; the Windows task
  # does, and the distro can't see it (docs/windows.md).
  if [[ $(uname -r) == *[Mm]icrosoft* ]]; then
    echo "info  On Windows, the t3-sandbox task keeps the PC awake, which doctor can't see from WSL  ->  powercfg /requests in Windows"
  else
    check "The host doesn't sleep when idle" "${fix}t3-sandbox up, then systemctl status t3-sandbox-stay-awake" inhibited
  fi
fi
check "GitHub is signed in" "${fix}t3-sandbox up" as_agent 'gh auth status'
# Each agent is still told it's in the sandbox (agents-told.sh says why).
# Piped in, so a sandbox set up by an older version is checked too.
out=$(as_agent "bash -s -- $(printf %q "$agents") $(printf %q "$fix")" <"$(dirname "$0")/../sandbox/agents-told.sh" 2>&1) ||
  failed=1
# No verdict lines means it couldn't run at all, as when su fails.
if grep -E '^(ok|FAIL) ' <<<"$out" >/dev/null; then
  echo "$out"
else
  echo "FAIL  Couldn't check whether the agents are told they're in the sandbox (${out//$'\n'/; })  ->  ${fix}t3-sandbox up"
  failed=1
fi
# The agent config's refresh (agent-config.sh), for information: one that's
# behind isn't a broken sandbox.
out=$(as_agent 'cat ~/.local/state/t3-sandbox/agent-config-status 2>/dev/null')
[[ -z $out ]] || echo "info  Your agent config isn't current: ${out//$'\n'/; }  ->  ${fix}t3-sandbox up retries"
# The agents' sign-ins, for information: they never fail doctor.
bash "$(dirname "$0")/sign-ins.sh" "$name" "$agents" doctor

echo
bash "$(dirname "$0")/limits.sh" "$name" "${T3_SANDBOX_MEMORY:-}" "${T3_SANDBOX_CPUS:-}" "${T3_SANDBOX_CPU_PRIORITY:-}" cli ||
  failed=1

exit $failed
