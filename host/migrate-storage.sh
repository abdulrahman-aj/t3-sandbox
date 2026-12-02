#!/usr/bin/env bash
# Cap a sandbox whose storage has no size limit: hosts set up on a btrfs
# /var/lib by t3-sandbox 0.1.2 or older have pool `default` straight on the
# host's filesystem. This recreates it as a POOL_SIZE file, as new hosts
# get, by moving the sandbox and its snapshots to a temporary pool and back
# (Incus can't rename pools). The sandbox is stopped meanwhile. Each step
# checks the state the last one left, so a re-run after a failure carries on.
set -euo pipefail
# Incus translates its output; the checks below match English.
export LC_ALL=C

name=${1:?usage: migrate-storage.sh NAME POOL_SIZE}
size=${2:?usage: migrate-storage.sh NAME POOL_SIZE}
tmp=t3-sandbox-migrate

die() { echo "$1" >&2; exit 1; }
exists() { incus storage show "$1" >/dev/null 2>&1; }
capped() { [[ -n $(incus storage get default size 2>/dev/null) ]]; }
# The sandbox's pool, or nothing if there is no sandbox.
pool() { incus list --format csv --columns nb | awk -F, -v n="$name" '$1 == n { print $2 }'; }
running() { [[ $(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }') == RUNNING ]]; }
# Incus reads a pool's config from stdin when it isn't a terminal, and would
# wait for an agent's open pipe.
create() { incus storage create "$@" </dev/null; }

if exists default && capped && ! exists "$tmp" && incus profile device get default root pool >/dev/null 2>&1; then
  echo "$name's storage is already capped at $(incus storage get default size)"
  exit 0
fi

# Checked before any change: Incus would reject a bad size only once the old
# pool is gone. Incus takes "40GiB" (binary) and "40GB" (decimal), as numfmt
# does without the B.
[[ $size =~ ^[0-9]+([KMGTPE]iB|[kMGTPE]B|B)?$ ]] || die "POOL_SIZE must look like 40GiB, not $size"
cap=$(numfmt --from=auto "${size%B}")

# Only what t3-sandbox makes, so nothing else is moved or deleted. Checked on
# every run with work left: a move that fails between Incus deleting the
# source and renaming the copy leaves the sandbox under another name, which
# this then reports.
# Standalone assignments so a failed query aborts instead of reading as empty.
projects=$(incus project list --format csv --columns n)
[[ $projects == "default (current)" ]] || die "refusing: other Incus projects exist"
instances=$(incus list --format csv --columns n)
[[ -z $instances || $instances == "$name" ]] || die "refusing: instances other than $name exist: ${instances//$'\n'/ }"

if exists default && ! capped; then
  volumes=$(incus storage volume list default --format csv --columns tn)
  while IFS=, read -r type vol; do
    # Incus 6.0 also lists each snapshot, as NAME/SNAPSHOT.
    [[ -z $type || $type == image || ($type == container && $vol == "$name") ||
      ($type == "container (snapshot)" && $vol == "$name"/*) ]] ||
      die "refusing: pool default holds more than $name and cached images ($type $vol)"
  done <<<"$volumes"
  # The temporary pool holds one copy at a time. It may grow to all but
  # 1 GiB of the free space, so a sandbox bigger than POOL_SIZE still fits
  # for the measurement below, and the host never fills up.
  free=$(df -B1 --output=avail /var/lib/incus | tail -1)
  ((free >= cap)) || die "refusing: /var/lib/incus has $(numfmt --to=iec-i "$free")B free, less than POOL_SIZE ($size)"

  read -rp "Stop $name, move it into a $size file and start it again? [y/N] " answer
  [[ $answer == [yY] ]] || exit 1
  if [[ $(pool) == default ]]; then
    exists "$tmp" || create "$tmp" btrfs size=$((free - (1 << 30)))
    ! running || incus stop "$name"
    incus move "$name" --storage "$tmp"
  fi
  if [[ $(pool) == "$tmp" ]]; then
    used=$(incus storage info "$tmp" --bytes | sed -n 's/^ *space used: "\([0-9]*\)"$/\1/p')
    [[ $used =~ ^[0-9]+$ ]] || die "couldn't read how much of pool $tmp $name uses"
    # Room to keep working: a pool that starts nearly full is no use.
    if ((used > cap * 8 / 10)); then
      # Incus may have autostarted it there after a host reboot.
      ! running || incus stop "$name"
      incus move "$name" --storage default
      incus config device remove "$name" root
      incus storage delete "$tmp"
      incus start "$name"
      die "$name and its snapshots take $(numfmt --to=iec-i "$used")B, too close to POOL_SIZE ($size). It's back as it was.
Raise T3_SANDBOX_POOL_SIZE, or delete old snapshots (t3-sandbox restore lists them), and run this again."
    fi
  fi
  # Image volumes are unpacked copies; the images themselves stay. Listed
  # again: Incus may have pruned a cached image during the move.
  volumes=$(incus storage volume list default --format csv --columns tn)
  while IFS=, read -r type vol; do
    [[ $type != image ]] || incus storage volume delete default "image/$vol"
  done <<<"$volumes"
  ! incus profile device get default root pool >/dev/null 2>&1 || incus profile device remove default root
  incus storage delete default
fi
exists default || create default btrfs size="$size"
incus profile device get default root pool >/dev/null 2>&1 ||
  incus profile device add default root disk path=/ pool=default
if [[ $(pool) == "$tmp" ]]; then
  ! running || incus stop "$name"
  incus move "$name" --storage default
  # The move pinned the pool in the sandbox's own config; the profile's root
  # names the same pool, as on a new host.
  incus config device remove "$name" root
fi
! exists "$tmp" || incus storage delete "$tmp"
[[ -z $(pool) ]] || running || incus start "$name"
echo "$name's storage is capped at $(incus storage get default size)"
