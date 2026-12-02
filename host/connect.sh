#!/usr/bin/env bash
# One-time logins: Tailscale, GitHub, agent config, and T3 remote access.
# Idempotent: re-running refreshes the token and agent-config links.
set -euo pipefail

name=${1:?usage: connect.sh NAME [AGENT_CONFIG]}
agent_config=${2:-}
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
# untagged sandbox could SSH into its host as the user. Tagging a device that
# is already logged in takes one more login. --reset makes this the device's
# whole configuration, so settings from an older run can't make it fail.
tag=tag:t3-sandbox
policy=$(dirname "$0")/tailnet-policy.md
# jq inside, where it's installed; the host may not have it.
# shellcheck disable=SC2016 # expanded by the sandbox's shell
ts_jq() { incus exec "$name" -- sh -c 'tailscale status --json | jq "$@"' sh "$@"; }
# shellcheck disable=SC2016 # a jq variable
tagged() { ts_jq -e --arg t "$tag" '.Self.Tags // [] | index($t)' >/dev/null 2>&1; }
# The policy's test names the user's login, which only an untagged device
# still shows.
login=$(ts_jq -r '.User[(.Self.UserID | tostring)].LoginName // empty' 2>/dev/null || true)
# Filled into the test lines only, so the text explaining YOUR_LOGIN still
# reads right; left for the user when unknown (a device never logged in).
show_policy() { sed "${login:+/\"proto\"/s/YOUR_LOGIN/$login/g}" "$policy" >&2; }
up=(tailscale up --reset --hostname="$name" --operator=agent --advertise-tags="$tag")
if ! tagged && ts_jq -e '.BackendState == "Running"' >/dev/null 2>&1; then
  up+=(--force-reauth)
fi
if ! incus exec "$name" -- "${up[@]}"; then
  # Already tagged, so Tailscale's error above is the problem, not the policy.
  tagged && exit 1
fi
if ! tagged; then
  echo "$name isn't tagged $tag yet." >&2
  show_policy
  exit 1
fi
# Tagged isn't enough without the policy's other parts; a smoke check, since
# the policy's test is what enforces it.
if ! as_agent 'bash /usr/local/share/t3-sandbox/isolated.sh' >&2; then
  echo "$name can still reach your other devices." >&2
  show_policy
  exit 1
fi

# Reuses this host's GitHub login and identity so agents can clone and push.
gh auth token | as_agent 'gh auth login --with-token && gh auth setup-git'
as_agent "git config --global user.name $(printf %q "$git_name")"
as_agent "git config --global user.email $(printf %q "$git_email")"

# Optional personal agent instructions and skills: a GitHub repo (owner/name)
# whose `make install` deploys them, as on your other machines. Cloned with
# the GitHub login above, so it may be private.
if [[ -n $agent_config ]]; then
  as_agent "[ -d ~/agent-config ] || gh repo clone $(printf %q "$agent_config") ~/agent-config"
  # An existing clone of another repo would otherwise be installed silently.
  # Its origin by URL: gh repo view alone may pick an upstream remote. A
  # separate step, so a missing origin fails here instead of gh falling back
  # to the current directory.
  origin=$(as_agent 'git -C ~/agent-config remote get-url origin')
  cloned=$(as_agent "gh repo view $(printf %q "$origin") --json nameWithOwner --jq .nameWithOwner")
  [[ ${cloned,,} == "${agent_config,,}" ]] ||
    { echo "/home/agent/agent-config in $name is a clone of $cloned, not $agent_config; delete it to switch" >&2; exit 1; }
  as_agent 'make -C ~/agent-config install'
fi

# T3's background service (provision-user.sh installs it) stays on loopback,
# published to the tailnet over HTTPS: T3 refuses to link over plain http, and
# a pairing code is still the lock. `t3 up` turns LAN access and T3 Connect
# off if anything turned them on.
as_agent 't3 up --no-lan --no-connect --yes'
as_agent 'tailscale serve --bg --https=443 http://127.0.0.1:3773'
