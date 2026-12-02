#!/usr/bin/env bash
# Measure the sandbox's low CPU priority: with the sandbox busy on every CPU,
# the host's work must take about as long as on an idle machine, as it does
# not at normal priority; and with the host idle, the sandbox must get every
# CPU. Run on the host (test/host-setup.sh runs it in its VM), as root.
# Usage: test/cpu-priority.sh NAME
set -euo pipefail

name=${1:?usage: cpu-priority.sh NAME}
export T3_SANDBOX_NAME=$name
cpus=$(nproc)

# Wall time in ms of a fixed amount of CPU work on every CPU: the host's
# stand-in for a game. It runs in incus-agent's system.slice service, a
# sibling of the sandbox's cgroup with the same default weight (100) as
# user.slice, where a desktop's apps run.
work() {
  local start
  start=$(date +%s%N)
  for _ in $(seq "$cpus"); do awk 'BEGIN { for (i = 0; i < 5e7; i++) s += i }' & done
  wait
  echo $((($(date +%s%N) - start) / 1000000))
}
# Twice as many busy processes in the sandbox as there are CPUs. Detached
# from incus exec's streams, so it returns at once.
spin() {
  for _ in $(seq $((2 * cpus))); do incus exec "$name" -- sh -c 'setsid -f yes >/dev/null 2>&1 </dev/null'; done
}
stop() { incus exec "$name" -- pkill -x yes || true; }
sandbox_usec() { incus exec "$name" -- cat /sys/fs/cgroup/cpu.stat | awk '$1 == "usage_usec" { print $2 }'; }
trap stop EXIT

t3-sandbox limits priority=normal >/dev/null
idle=$(work)
spin
normal=$(work)
# The setting's value (low), so this drops the override.
t3-sandbox limits priority=low >/dev/null
low=$(work)
u0=$(sandbox_usec)
sleep 5
u1=$(sandbox_usec)
stop
share=$(((u1 - u0) / 50000 / cpus)) # percent of all CPUs over 5 s

echo "host work on $cpus CPUs: ${idle} ms idle; with the sandbox busy, ${normal} ms at normal priority" \
  "and ${low} ms at low; an idle host left the busy sandbox ${share}% of the CPUs"
# Normal priority splits the CPUs about evenly, so the host's work takes
# about twice as long; this shows the measurement can see contention.
((normal * 100 > idle * 150)) || { echo "FAIL: no contention at normal priority" >&2; exit 1; }
((low * 100 < idle * 125)) || { echo "FAIL: the host didn't win at low priority" >&2; exit 1; }
((share >= 90)) || { echo "FAIL: the sandbox didn't get the idle CPUs" >&2; exit 1; }
