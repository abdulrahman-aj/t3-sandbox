#!/usr/bin/env bash
# Update everything installed in the sandbox. Runs as root inside it, from
# t3-sandbox-update.service: nightly by its timer, on demand by `t3-sandbox update`.
set -euo pipefail

# Tailscale, Docker and gh come from apt too. Nobody is there to answer, so:
# keep local config files instead of asking, wait for an agent's own apt run
# instead of failing on its lock, and fail on a failed index download instead
# of upgrading from stale indexes.
export DEBIAN_FRONTEND=noninteractive
apt=(apt-get -y -o DPkg::Lock::Timeout=600)
# The lock timeout doesn't cover the index lock that `apt-get update` takes,
# and Ubuntu's apt-daily or an agent may hold it; ten tries a minute apart,
# which also ride out a brief mirror outage.
for attempt in {1..10}; do
  "${apt[@]}" -o APT::Update::Error-Mode=any update && break
  ((attempt < 10)) || exit 1
  sleep 60
done
"${apt[@]}" -o Dpkg::Options::=--force-confold full-upgrade
"${apt[@]}" autoremove

# mise.toml asks for "latest" (node "lts"), so upgrade moves each to the
# newest. mise skips releases younger than a day, so a bad one has a day to
# be pulled. Agent processes already running keep their version until they
# exit; new ones get the new version. mise upgrade deletes old versions only
# after a grace period, so running agents keep theirs.
# `t3 update --yes` restarts T3 only when there's a new version. A thread
# caught mid-command loses that command, but T3 resumes the thread and the
# agent runs it again.
su - agent -c 'mise self-update --yes && mise upgrade && t3 update --yes'

# The user's agent config, if `up` set one up (agent-config.sh). Its
# problems show in doctor as info and never fail the update.
su - agent -c 'bash /usr/local/share/t3-sandbox/agent-config.sh nightly' || true

# Time of the last successful update. t3-sandbox doctor fails once it's two days
# old, which catches a timer that stopped running or keeps failing, even after
# a reboot clears systemd's failed state.
touch /var/lib/t3-sandbox-updated
