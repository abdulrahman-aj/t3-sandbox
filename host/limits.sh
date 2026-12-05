#!/usr/bin/env bash
# Show or change the sandbox's memory, CPU and CPU priority limits. Incus
# writes changes straight to the running container's cgroup, so nothing
# restarts, and keeps them across restarts.
#
# Three layers, each overriding the one before: built-in defaults, settings
# (T3_SANDBOX_MEMORY, T3_SANDBOX_CPUS, T3_SANDBOX_CPU_PRIORITY), and
# overrides from the first `up` or `t3-sandbox limits KEY=VALUE`. The instance
# stores the limits Incus applies and the overrides in user.t3-sandbox.KEY,
# so one sandbox's overrides never touch another's. They outlast `up` until
# `t3-sandbox limits reset` removes them. `up` and every change apply the
# overrides and the current settings.
#
# Usage: limits.sh NAME MEMORY CPUS PRIORITY sync
#        limits.sh NAME MEMORY CPUS PRIORITY cli [reset] [KEY=VALUE...]
#        limits.sh NAME MEMORY CPUS PRIORITY check
#        limits.sh NAME MEMORY CPUS PRIORITY prompt KEY...
# MEMORY, CPUS and PRIORITY are the settings; empty means the default. cli
# with no arguments shows the limits; sync applies them (for create.sh).
set -euo pipefail
usage="usage: t3-sandbox limits [reset] [memory=SIZE] [cpus=N|all] [priority=low|normal]"
name=${1:?usage: limits.sh NAME MEMORY CPUS PRIORITY sync|cli|check|prompt [ARG...]}
shift
die() { echo "t3-sandbox limits: $*" >&2; exit 1; }

keys=(memory cpus priority)
declare -A incus_key=([memory]=limits.memory [cpus]=limits.cpu [priority]=limits.cpu.allowance)
# Online CPUs, from a list like 0-7,12-15. nproc would honour this shell's
# affinity and OMP_NUM_THREADS instead.
host_cpus=$(awk -F, '{ for (i = 1; i <= NF; i++) { n += split($i, r, "-") == 2 ? r[2] - r[1] + 1 : 1 } print n }' \
  /sys/devices/system/cpu/online)

# Whole numbers only, as Incus parses them. A unit is required, so memory=8
# (8 bytes) is caught as a typo.
bytes() {
  [[ $1 =~ ^([1-9][0-9]{0,6})(kB|MB|GB|TB|KiB|MiB|GiB|TiB)$ ]] || return 1
  local -A mult=([kB]=1000 [MB]=1000000 [GB]=1000000000 [TB]=1000000000000 [KiB]=1024 [MiB]=1048576 [GiB]=1073741824
    [TiB]=1099511627776)
  echo $((BASH_REMATCH[1] * mult[${BASH_REMATCH[2]}]))
}
human() { awk -v b="$1" 'BEGIN { split("B KiB MiB GiB TiB", u); for (i = 1; b >= 1024 && i < 5; i++) b /= 1024; printf(i == 1 ? "%d%s" : "%.1f%s", b, u[i]) }'; }

# Prints an error for an invalid VALUE of KEY; LABEL names where it came from.
invalid() {
  local label=$1 key=$2 value=$3
  case $key in
    memory) bytes "$value" >/dev/null || echo "$label=$value: expected a size like 8GiB or 512MiB" ;;
    cpus)
      if [[ $value != all && ! $value =~ ^[1-9][0-9]{0,4}$ ]]; then
        echo "$label=$value: expected a number of CPUs, or all"
      elif [[ $value != all ]] && ((value > host_cpus)); then
        echo "$label=$value: this host has $host_cpus CPUs"
      fi
      ;;
    priority) [[ $value == low || $value == normal ]] || echo "$label=$value: expected low or normal" ;;
  esac
}

# Settings, with the defaults. The memory limit is a ceiling, not a
# reservation, that leaves the host room if an agent runs away: 16 GiB, but
# never more than three quarters of the host's RAM, rounded down to a whole
# GiB, or to a MiB when that's under 1 GiB. The quarter keeps the host's own
# programs and kernel running, so a runaway job dies inside the sandbox
# instead of freezing the host. A setting or override above the RAM still
# applies, as asked: swap or zram can make room for it.
mib=$(awk '$1 == "MemTotal:" { print int($2 * 3 / 4 / 1024) }' /proc/meminfo)
if ((mib >= 16384)); then default_memory=16GiB
elif ((mib >= 1024)); then default_memory=$((mib / 1024))GiB
else default_memory=${mib}MiB
fi
declare -A setting=([memory]=${1:-$default_memory} [cpus]=${2:-all} [priority]=${3:-low})
shift 3
declare -A var=([memory]=T3_SANDBOX_MEMORY [cpus]=T3_SANDBOX_CPUS [priority]=T3_SANDBOX_CPU_PRIORITY)
for key in "${keys[@]}"; do
  err=$(invalid "${var[$key]}" "$key" "${setting[$key]}")
  [[ -z $err ]] || die "$err"
done
# Every CPU is all of them, however it's spelled.
[[ ${setting[cpus]} != "$host_cpus" ]] || setting[cpus]=all

reset='' wants=()
case ${1-} in
  check) exit 0 ;;
  prompt)
    shift
    for key in "$@"; do
      case $key in
        memory) question="Memory limit [$default_memory]" ;;
        cpus) question="CPUs [all $host_cpus]" ;;
        worker)
          # shellcheck source=host/worker.sh
          source "$(dirname "$0")/worker.sh"
          prompt_worker
          continue
          ;;
        *) die "cannot prompt for '$key'" ;;
      esac
      while IFS= read -r -p "$question: " value && [[ -n $value ]]; do
        err=$(invalid "$key" "$key" "$value")
        if [[ -n $err ]]; then
          echo "t3-sandbox limits: $err" >&2
          continue
        fi
        [[ $key != cpus || $value != "$host_cpus" ]] || value=all
        printf '%s=%s\n' "$key" "$value"
        break
      done
    done
    exit 0
    ;;
  sync)
    shift
    (($# == 0)) || die "sync takes no arguments"
    action=sync
    ;;
  cli)
    shift
    action=show
    (($# == 0)) || action=change
    for arg in "$@"; do
      key=${arg%%=*} value=${arg#*=}
      case $arg in
        reset) reset=1 ;;
        memory=* | cpus=* | priority=*)
          err=$(invalid "$key" "$key" "$value")
          [[ -z $err ]] || die "$err"
          [[ $key != cpus || $value != "$host_cpus" ]] || value=all
          wants+=("$key=$value")
          ;;
        *) die "unknown argument '$arg'"$'\n'"$usage" ;;
      esac
    done
    ;;
  *) die "unknown action '${1-}'" ;;
esac

# incus reads YAML config from a non-terminal stdin, so an agent's open pipe
# would stall it.
exec </dev/null

# Our value of KEY from Incus's VALUE, the reverse of incus_value.
ours() {
  case $1 in
    memory) echo "${2:-none}" ;;
    cpus) if [[ -z $2 || $2 == "$host_cpus" ]]; then echo all; else echo "$2"; fi ;;
    priority) case $2 in '' | 100%) echo normal ;; 1%) echo low ;; *) echo "allowance $2" ;; esac ;;
  esac
}
# Incus's value of KEY; empty means the key is left unset.
incus_value() {
  case $1 in
    memory) echo "$2" ;;
    cpus) [[ $2 == all ]] || echo "$2" ;;
    # cpu.weight = this percentage (Incus's ParseCPU). 1 against the 100
    # that the host's own slices get: under contention the host gets about
    # 99% of the CPU, while an idle host leaves the sandbox all of it.
    # limits.cpu.priority alone only lowers the weight to 90.
    priority) [[ $2 == normal ]] || echo 1% ;;
  esac
}
same() {
  if [[ $1 == memory ]]; then [[ $(bytes "$2") == "$(bytes "$3")" ]]; else [[ $2 == "$3" ]]; fi
}
# A key's value in `incus config show` YAML, unquoted; empty if unset. Any
# indentation: Incus 6 and 7 indent differently.
yaml_get() {
  awk -v k="$2:" '{ sub(/^[ \t]+/, "") } index($0, k " ") == 1 { v = substr($0, length(k) + 2); gsub(/^["\047]|["\047]$/, "", v); print v }' <<<"$1"
}

if ! incus info "$name" >/dev/null 2>&1; then die "$name doesn't exist: run t3-sandbox up"; fi
# CSV status comes from the API untranslated; awk reads all input, so no SIGPIPE.
state=$(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }')

# applied: Incus's own values on the instance; effective: ours, after
# profiles (a sandbox from 0.1.2 has its memory limit on profile t3-sandbox
# until this first runs); override: ours, from user.t3-sandbox.KEY.
declare -A applied=() effective=() override=()
read_config() {
  local local_cfg eff_cfg key
  local_cfg=$(incus config show "$name")
  eff_cfg=$(incus config show --expanded "$name")
  for key in "${keys[@]}"; do
    applied[$key]=$(yaml_get "$local_cfg" "${incus_key[$key]}")
    effective[$key]=$(ours "$key" "$(yaml_get "$eff_cfg" "${incus_key[$key]}")")
    override[$key]=$(yaml_get "$local_cfg" "user.t3-sandbox.$key")
  done
}
read_config

# Memory the sandbox can't give back: anon and shared memory (Incus gives a
# capped container no swap), kernel memory, and mapped files (the code of
# running programs, which it would page in again at once). The rest is file
# cache that the kernel drops under a lower limit. Prints that, the cache,
# and CPU time in microseconds; fails unless it read all of them. Read inside
# the sandbox, where its cgroup namespace shows its own cgroup at the root.
stats() {
  local raw
  raw=$(incus exec "$name" -- cat /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.stat /sys/fs/cgroup/cpu.stat) ||
    return 1
  awk 'NR == 1 { cur = $1 } { s[$1] = $2 }
    END {
      if (cur !~ /^[0-9]+$/ || !("active_file" in s) || !("inactive_file" in s) || !("file_mapped" in s) ||
          !("usage_usec" in s)) exit 1
      held = cur - s["active_file"] - s["inactive_file"] + s["file_mapped"]; if (held > cur) held = cur
      print held, cur - held, s["usage_usec"]
    }' <<<"$raw"
}

if [[ $action != show ]]; then
  declare -A new=() target=()
  for key in "${keys[@]}"; do
    new[$key]=${override[$key]}
    [[ -z $reset ]] || new[$key]=
  done
  for want in "${wants[@]}"; do
    key=${want%%=*} value=${want#*=}
    # Asking for the setting's value drops the override, so the setting
    # applies again when it changes.
    if same "$key" "$value" "${setting[$key]}"; then new[$key]=; else new[$key]=$value; fi
  done
  for key in "${keys[@]}"; do target[$key]=${new[$key]:-${setting[$key]}}; done

  # A memory limit below what the sandbox holds is one Incus applies anyway:
  # the kernel drops cache, then kills processes in the sandbox (maybe T3 or
  # an agent) until the rest fits. Refused instead, with 10% headroom so the
  # programs' own files still fit in cache. Any state but stopped: Incus
  # also applies limits to a frozen (paused) container. The other keys are
  # refused with it, as for any invalid argument, so a command applies whole
  # or not at all and the user never has to work out which half stuck.
  if [[ $state != STOPPED ]]; then
    target_bytes=$(bytes "${target[memory]}")
    current_bytes=$(bytes "${effective[memory]}" || echo $((1 << 62)))
    if ((target_bytes < current_bytes)); then
      out=$(stats) || die "couldn't read $name's memory use, so the memory limit is unchanged"
      read -r held _ _ <<<"$out"
      need=$((held + held / 10))
      if ((target_bytes < need)); then
        die "memory=${target[memory]} is below the $(human "$held") that $name's processes hold. The kernel" \
          "would kill processes in the sandbox, maybe T3 or an agent, until they fit. Pick" \
          "$(((need >> 30) + 1))GiB or more, or stop work in the sandbox first. Nothing changed. To take load" \
          "off the host now, lower cpus alone, which applies at once and kills nothing."
      fi
    fi
  fi

  # Every value goes in one set, so Incus applies them in one update and the
  # memory limit goes straight to the checked value. Only keys that are being
  # removed (never limits.memory) need unsets after it.
  sets=() unsets=()
  for key in "${keys[@]}"; do
    value=$(incus_value "$key" "${target[$key]}")
    if [[ -n $value ]]; then
      [[ $value == "${applied[$key]}" ]] || sets+=("${incus_key[$key]}=$value")
    elif [[ -n ${applied[$key]} ]]; then
      unsets+=("${incus_key[$key]}")
    fi
    if [[ -n ${new[$key]} ]]; then
      [[ ${new[$key]} == "${override[$key]}" ]] || sets+=("user.t3-sandbox.$key=${new[$key]}")
    elif [[ -n ${override[$key]} ]]; then
      unsets+=("user.t3-sandbox.$key")
    fi
  done
  ((${#sets[@]} == 0)) || incus config set "$name" "${sets[@]}"
  for key in "${unsets[@]}"; do incus config unset "$name" "$key"; done
  read_config
fi

if [[ $action == sync ]]; then
  kept=
  for key in "${keys[@]}"; do
    [[ -z ${override[$key]} ]] || kept+=" $key=${override[$key]}"
  done
  [[ -z $kept ]] || echo "Limit overrides stay:$kept. t3-sandbox limits reset removes them."
  exit 0
fi

declare -A use=([memory]=${state,,} [cpus]='' [priority]='')
if [[ $state == RUNNING ]]; then
  start=$(date +%s%N)
  out0=$(stats) || die "couldn't read $name's resource use"
  sleep 1
  out1=$(stats) || die "couldn't read $name's resource use"
  end=$(date +%s%N)
  read -r _ _ cpu0 <<<"$out0"
  read -r held cache cpu1 <<<"$out1"
  use[memory]="$(human "$held") + $(human "$cache") cache"
  use[cpus]=$(awk -v c=$((cpu1 - cpu0)) -v t=$((end - start)) 'BEGIN { printf "%.1f", c * 1000 / t }')
fi
row() { printf '%-10s%-12s%-12s%s\n' "$@"; }
row "" LIMIT SETTING "IN USE"
marks=
for key in "${keys[@]}"; do
  mark=
  if [[ -n ${override[$key]} ]]; then
    mark=" *"
  elif ! same "$key" "${effective[$key]}" "${setting[$key]}"; then
    mark=" !"
  fi
  marks+=$mark
  row "$key" "${effective[$key]}$mark" "${setting[$key]}" "${use[$key]}"
done
[[ $marks != *'*'* ]] || echo "* Override. t3-sandbox limits reset goes back to the setting."
[[ $marks != *'!'* ]] || echo "! The setting changed since it was applied. t3-sandbox limits reset applies it."
