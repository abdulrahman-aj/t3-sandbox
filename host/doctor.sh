#!/usr/bin/env bash
# Check that the sandbox works end to end, from this host's point of view.
# Prints every check with a fix for each failure; exits 1 if any failed.
set -uo pipefail # no -e: a failed check must not hide the ones after it

name=${1:?usage: doctor.sh NAME}
as_agent() { incus exec "$name" -- su - agent -c "$1"; }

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
  echo "FAIL  $name is running (state: ${state:-missing})  ->  make up NAME=$name"
  exit 1
fi
echo "ok    $name is running"

check "Tailscale is connected" "make up NAME=$name" \
  as_agent 'tailscale status --json | jq -e ".BackendState == \"Running\""'
check "T3 service is running" "make up NAME=$name" \
  as_agent 'systemctl --user is-active --quiet t3code.service'
# Fetched from this host over the tailnet: the same path a linked T3 takes.
# Retries because Serve answers 502 while T3 is still starting, as it is right
# after `make update` or `make up` restarts it.
dns=$(as_agent 'tailscale status --json | jq -r .Self.DNSName' 2>/dev/null)
url=https://${dns%.}/
check "T3 answers at $url" "make up NAME=$name" curl -fsS -o /dev/null --max-time 5 --retry 30 --retry-delay 1 --retry-all-errors --retry-max-time 60 "$url"
# Two days, so one missed night (host off) doesn't fail it.
check "Updated in the last two days" "make update NAME=$name" \
  incus exec "$name" -- sh -c 'find /var/lib/t3-sandbox-updated -mmin -2880 2>/dev/null | grep -q .'
check "GitHub is signed in" "make up NAME=$name" as_agent 'gh auth status'
check "Claude is signed in" "make up NAME=$name" as_agent 'claude auth status'
check "Codex is signed in" "make up NAME=$name" as_agent 'codex login status'
check "OpenCode Go is signed in" "make up NAME=$name" as_agent 'opencode auth list | grep -q "OpenCode Go"'
# agy's login lives in a profile private to T3, so only T3 knows; this reads the
# provider status T3 last cached. Internal file: if T3 moves it, this fails.
check "Antigravity is signed in (T3's last check)" "T3: $name Settings -> Providers -> Antigravity" \
  as_agent 'jq -e ".auth.status == \"authenticated\"" ~/.t3/caches/antigravity.json'

exit $failed
