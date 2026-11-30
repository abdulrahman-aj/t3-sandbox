#!/usr/bin/env bash
# Check that the sandbox works end to end, from this host's point of view.
# Prints every check with a fix for each failure; exits 1 if any failed.
set -uo pipefail # no -e: a failed check must not hide the ones after it

name=${1:?usage: doctor.sh NAME}
as_agent() { incus exec "$name" -- su - agent -c "$1"; }
# Fixes repeat a non-default name, so following them acts on this sandbox.
fix=${T3_SANDBOX_NAME:+T3_SANDBOX_NAME=$T3_SANDBOX_NAME }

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
check "Tailscale device is tagged tag:t3-sandbox" "${fix}t3-sandbox up" \
  as_agent 'tailscale status --json | jq -e ".Self.Tags // [] | index(\"tag:t3-sandbox\")"'
# Run inside, where its probes start: the sandbox reaching your devices
# means the tailnet policy still lets tagged devices through.
out=$(as_agent 'bash /usr/local/share/t3-sandbox/isolated.sh' 2>&1)
case $? in
  0) echo "ok    $name opened no SSH or HTTPS connection to your online tailnet devices (smoke check)" ;;
  1) echo "FAIL  $name connected to your other tailnet devices (${out//$'\n'/; })  ->  see $(dirname "$0")/tailnet-policy.md"
     failed=1 ;;
  *) echo "FAIL  isolation check didn't run in $name  ->  ${fix}t3-sandbox up"
     failed=1 ;;
esac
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
check "GitHub is signed in" "${fix}t3-sandbox up" as_agent 'gh auth status'
check "Claude is signed in" "${fix}t3-sandbox up" as_agent 'claude auth status'
check "Codex is signed in" "${fix}t3-sandbox up" as_agent 'codex login status'
check "OpenCode Go is signed in" "${fix}t3-sandbox up" as_agent 'opencode auth list | grep -q "OpenCode Go"'
# agy's login lives in a profile private to T3, so only T3 knows; this reads the
# provider status T3 last cached. Internal file: if T3 moves it, this fails.
check "Antigravity is signed in (T3's last check)" "T3: $name Settings -> Providers -> Antigravity" \
  as_agent 'jq -e ".auth.status == \"authenticated\"" ~/.t3/caches/antigravity.json'

exit $failed
