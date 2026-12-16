#!/usr/bin/env bash
# Keep the user's agent config (T3_SANDBOX_AGENT_CONFIG, a GitHub repo whose
# `make install` deploys their agent instructions and skills) current in the
# sandbox. Runs as the agent user: from host/connect.sh on every `up`, and
# from the nightly update (update.sh).
#
# Usage: agent-config.sh up REPO  (remember REPO, clone it if there's no
#                                  clone, refresh; an empty REPO turns the
#                                  refresh off)
#        agent-config.sh nightly  (refresh the remembered repo's clone, if any)
#
# A refresh fetches, fast-forwards the clone's default branch, runs `make
# install` and re-links the sandbox's skills, which an install may replace.
# A clone that's on another branch, has commits the default branch lacks, or
# has changes to tracked files is someone's work in progress, so it's left
# as it is, and a clone of another repo than the remembered one is never
# installed. Those and failures are never fatal, so up still publishes T3
# and prints the pairing link: the reason goes to a status file that doctor
# shows as info, since an agent config that's a day behind isn't a broken
# sandbox. Only a usage error exits non-zero.
set -euo pipefail

usage='usage: agent-config.sh up REPO | nightly'
mode=${1:?$usage}
clone=~/agent-config
state=~/.local/state/t3-sandbox
# Read by host/doctor.sh: why the clone isn't current, or no file.
status=$state/agent-config-status

# Also when the status file can't be written, so the note still reaches
# up's output and the trap below still exits 0.
note() {
  echo "agent-config: $*" >&2
  printf '%s\n' "$*" 2>/dev/null >"$status" || true
}
# Anything unexpected also reaches doctor, not only the journal. Set before
# the first step that can fail, the state directory's creation included.
trap 'note "the refresh failed (line $LINENO); see journalctl -u t3-sandbox-update or the output of up"; exit 0' ERR
mkdir -p "$state"

# up and the nightly run must not fetch, merge or install at the same time.
# Bounded, so a hung install can't block every later up.
exec 9>"$state/agent-config.lock"
flock -w 900 9 || { note "another refresh held the lock for 15 minutes; this one was skipped"; exit 0; }

case $mode in
  up)
    repo=${2-}
    if [[ -z $repo ]]; then
      rm -f "$state/agent-config-repo" "$status"
      exit 0
    fi
    # Before the clone, so the nightly run reports a clone that failed.
    printf '%s\n' "$repo" >"$state/agent-config-repo"
    if [[ ! -d $clone ]] && ! gh repo clone "$repo" "$clone" >&2; then
      note "couldn't clone $repo; check T3_SANDBOX_AGENT_CONFIG, then run t3-sandbox up again"
      exit 0
    fi
    ;;
  nightly)
    [[ -f $state/agent-config-repo ]] || exit 0
    repo=$(<"$state/agent-config-repo")
    [[ -d $clone ]] || { note "$clone is gone; t3-sandbox up clones it again"; exit 0; }
    ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac

g() { git -C "$clone" "$@"; }
# Before every fetch and install, the nightly one too: a clone of another
# repo, such as one left from an earlier setting or put there by hand, would
# otherwise have its Makefile run. Its origin by URL: gh repo view alone may
# pick an upstream remote. A separate step, so a missing origin fails here
# instead of gh falling back to the current directory.
if ! origin=$(g remote get-url origin) ||
  ! cloned=$(gh repo view "$origin" --json nameWithOwner --jq .nameWithOwner); then
  note "couldn't tell which repo $clone is a clone of; the next refresh tries again"
  exit 0
fi
if [[ ${cloned,,} != "${repo,,}" ]]; then
  note "$clone is a clone of $cloned, not $repo, so it's left as it is; delete it to switch"
  exit 0
fi
# set-head, so a default branch renamed on GitHub is followed.
if ! g fetch --quiet origin || ! g remote set-head origin --auto >/dev/null; then
  note "couldn't fetch from GitHub; the next refresh tries again"
  exit 0
fi
default=$(g symbolic-ref --short refs/remotes/origin/HEAD)
branch=$(g symbolic-ref --short -q HEAD || true)
if [[ $branch != "${default#origin/}" ]]; then
  note "$clone is on ${branch:-a detached HEAD}, not ${default#origin/}, so it's left as it is"
  exit 0
fi
# Untracked files don't count: an install may leave some. One the merge
# would overwrite makes it fail instead.
g update-index -q --refresh || true
if ! g diff-index --quiet HEAD --; then
  note "$clone has uncommitted changes, so it's left as it is"
  exit 0
fi
ahead=$(g rev-list --count "$default..HEAD")
if ((ahead)); then
  note "$clone has $ahead commit(s) that $default doesn't, so it's left as it is"
  exit 0
fi
if ! g merge --ff-only --quiet "$default"; then
  note "couldn't fast-forward $clone to $default"
  exit 0
fi

# Installed again only for a new revision, but until an install succeeds, so
# an interrupted or failed one is retried without waiting for a new commit.
rev=$(g rev-parse HEAD)
if [[ $(cat "$state/agent-config-installed" 2>/dev/null) != "$rev" ]]; then
  if ! T3_SANDBOX=1 make -C "$clone" install >&2; then
    note "make install failed at ${rev:0:12}; the next refresh tries again"
    exit 0
  fi
  printf '%s\n' "$rev" >"$state/agent-config-installed"
fi
bash "$(dirname "$0")/link-skills.sh"
rm -f "$status"
