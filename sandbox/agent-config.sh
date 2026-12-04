#!/usr/bin/env bash
# Keep the user's agent config (T3_SANDBOX_AGENT_CONFIG, a GitHub repo whose
# `make install` deploys their agent instructions and skills) current in the
# sandbox. Runs as the agent user: from host/connect.sh on every `up`, and
# from the nightly update (update.sh).
#
# Usage: agent-config.sh up REPO  (clone REPO if there's no clone, check the
#                                  clone is of REPO, remember it, refresh;
#                                  an empty REPO turns the refresh off)
#        agent-config.sh nightly  (refresh the remembered clone, if any)
#
# A refresh fetches, fast-forwards the clone's default branch, runs `make
# install` and re-links the sandbox's skills, which an install may replace.
# A clone that's on another branch, has commits the default branch lacks, or
# has changes to tracked files is someone's work in progress, so it's left
# as it is. Those and failures are never fatal: the reason goes to a status
# file that doctor shows as info, since an agent config that's a day behind
# isn't a broken sandbox. Only up's clone and its check that the clone is of
# REPO fail, as a wrong setting would.
set -euo pipefail

usage='usage: agent-config.sh up REPO | nightly'
mode=${1:?$usage}
clone=~/agent-config
state=~/.local/state/t3-sandbox
# Read by host/doctor.sh: why the clone isn't current, or no file.
status=$state/agent-config-status
mkdir -p "$state"

note() {
  echo "agent-config: $*" >&2
  printf '%s\n' "$*" >"$status"
}
# Anything unexpected also reaches doctor, not only the journal.
trap 'note "the refresh failed (line $LINENO); see journalctl -u t3-sandbox-update or the output of up"' ERR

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
    [[ -d $clone ]] || gh repo clone "$repo" "$clone"
    # An existing clone of another repo would otherwise be installed silently.
    # Its origin by URL: gh repo view alone may pick an upstream remote. A
    # separate step, so a missing origin fails here instead of gh falling back
    # to the current directory.
    origin=$(git -C "$clone" remote get-url origin)
    cloned=$(gh repo view "$origin" --json nameWithOwner --jq .nameWithOwner)
    if [[ ${cloned,,} != "${repo,,}" ]]; then
      echo "$clone in this sandbox is a clone of $cloned, not $repo; delete it to switch" >&2
      exit 1
    fi
    printf '%s\n' "$repo" >"$state/agent-config-repo"
    ;;
  nightly)
    [[ -f $state/agent-config-repo ]] || exit 0
    [[ -d $clone ]] || { note "$clone is gone; t3-sandbox up clones it again"; exit 0; }
    ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac

g() { git -C "$clone" "$@"; }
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
  if ! make -C "$clone" install >&2; then
    note "make install failed at ${rev:0:12}; the next refresh tries again"
    exit 0
  fi
  printf '%s\n' "$rev" >"$state/agent-config-installed"
fi
bash "$(dirname "$0")/link-skills.sh"
rm -f "$status"
