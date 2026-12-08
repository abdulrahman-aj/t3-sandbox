#!/usr/bin/env bash
# One-time logins: Tailscale, GitHub, agent config, and T3 remote access.
# Idempotent: re-running refreshes the token and agent-config links.
set -euo pipefail

usage='usage: connect.sh NAME [AGENT_CONFIG [WORKER]]'
name=${1:?$usage}
agent_config=${2:-}
# shellcheck source=host/worker.sh
source "$(dirname "$0")/worker.sh"
tags=$(worker_tags "$name" "${3:-}")
as_agent() { incus exec "$name" -- su - agent -c "$1"; }

# Checked before any login, so a missing identity fails here instead of giving the
# sandbox an empty one that Git rejects at commit time. git config exits 1 when
# the key is unset, which set -e would turn into an exit without this message.
git_name=$(git config user.name || true)
git_email=$(git config user.email || true)
[[ -n $git_name && -n $git_email ]] || { echo "set git user.name and user.email on this host" >&2; exit 1; }

# Joins the tailnet as its own device. Prints a login URL the first time.
# The agent user is the operator so T3 can publish itself over Tailscale Serve
# HTTPS, which T3 requires for linking from other machines.
# Tagged, so tailnet rules for the user's own devices don't cover it: an
# untagged sandbox could SSH into its host as the user. --reset makes this the
# device's whole configuration, so settings from an older run can't make it fail.
tag=tag:t3-sandbox
# shellcheck disable=SC2016 # a jq variable
tagged() { ts_jq "$name" -e --arg t "$tag" '.Self.Tags // [] | index($t)' >/dev/null 2>&1; }
# A starting daemon reports NoState or Starting, outside the network map and
# with no tags, until it reaches the control server. Wait for that rather than
# read the missing tags as a change, and never force a login on a timeout.
backend() { ts_jq "$name" -r '"\(.BackendState) \(.Self.InNetworkMap // false)"' 2>/dev/null || true; }
state=$(backend)
for _ in {1..30}; do
  [[ $state == 'NoState false' || $state == 'Starting false' ]] || break
  sleep 1
  state=$(backend)
done
if [[ $state == 'NoState false' || $state == 'Starting false' ]]; then
  echo "Tailscale in $name didn't reach the control server. Run t3-sandbox up again." >&2
  exit 1
fi
# The policy's test names the user's login, which only an untagged device
# still shows.
login=$(ts_jq "$name" -r '.User[(.Self.UserID | tostring)].LoginName // empty' 2>/dev/null || true)
show_policy() { bash "$(dirname "$0")/tailnet-policy.sh" "$login" >&2; }
up=(tailscale up --reset --hostname="$name" --operator=agent --advertise-tags="$tags" --ssh)
# Changing a logged-in device's tags takes one more login, whether Tailscale
# is running or stopped. Without --force-reauth, Tailscale expires the
# device's key and waits for a login without printing a link, which takes the
# sandbox off the tailnet. A device left in that state reports NeedsLogin, and
# the same flag recovers it. A new device has no tags, so it logs in this way
# too, which only prints its first login link.
if [[ $state == 'NeedsLogin '* ]] || ! tags_match "$name" "$tags" >/dev/null 2>&1; then
  up+=(--force-reauth)
fi
# Shown as it runs, for the login link, and kept so a failure names its fix:
# the policy only when Tailscale refused the tag.
out=$(mktemp)
trap 'rm -f "$out"' EXIT
if ! incus exec "$name" -- "${up[@]}" 2>&1 | tee "$out"; then
  if grep -Eqi 'tags.*(invalid|not permitted)' "$out"; then
    echo "Your tailnet policy doesn't let $name request $tags yet." >&2
    show_policy
  fi
  exit 1
fi
if ! tags_match "$name" "$tags" >/dev/null; then
  echo "$name's Tailscale tags do not match the expected set ($tags). $tag_fix" >&2
  tagged || show_policy
  exit 1
fi
# Tagged isn't enough without the policy's other parts; a smoke check, since
# the policy's test is what enforces it.
status=0
as_agent 'bash /usr/local/share/t3-sandbox/isolated.sh' >&2 || status=$?
case $status in
  0) ;;
  1) echo "$name can still reach your other devices." >&2
     show_policy
     exit 1 ;;
  *) echo "Couldn't check whether $name reaches your other devices; the reason is above." >&2
     exit 1 ;;
esac

# Reuses this host's GitHub login and identity so agents can clone and push.
gh auth token | as_agent 'gh auth login --with-token && gh auth setup-git'
as_agent "git config --global user.name $(printf %q "$git_name")"
as_agent "git config --global user.email $(printf %q "$git_email")"

# Optional personal agent instructions and skills: a GitHub repo (owner/name)
# whose `make install` deploys them, as on your other machines. Cloned with
# the GitHub login above, so it may be private, and kept current on every up
# and nightly (agent-config.sh); an empty setting turns that off.
as_agent "bash /usr/local/share/t3-sandbox/agent-config.sh up $(printf %q "$agent_config")"
# Again after agent-config, whose install may have replaced the skills folders.
as_agent 'bash /usr/local/share/t3-sandbox/link-skills.sh'

# T3's background service (provision-user.sh installs it) stays on loopback,
# published to the tailnet over HTTPS: T3 refuses to link over plain http, and
# a pairing code is still the lock. `t3 up` turns LAN access and T3 Connect
# off if anything turned them on.
as_agent 't3 up --no-lan --no-connect --yes'
# Also takes the desktop off 443, where older versions served it, or stops up.
as_agent 'bash /usr/local/share/t3-sandbox/serve-t3.sh'

dns=$(ts_jq "$name" -r .Self.DNSName)
status=0
bash "$(dirname "$0")/t3-ready.sh" "$name" "https://${dns%.}/" up || status=$?
if ((status == 1)); then
  show_policy
fi
exit "$status"
