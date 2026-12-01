#!/usr/bin/env bash
# Show or change the sandbox's memory, CPU and CPU priority limits. Incus
# writes changes straight to the running container's cgroup, so nothing
# restarts, and keeps them across restarts.
#
# Three layers, each overriding the one before: built-in defaults, settings
# (T3_SANDBOX_MEMORY, T3_SANDBOX_CPUS, T3_SANDBOX_CPU_PRIORITY), and
# overrides from `t3-sandbox limits KEY=VALUE`. Settings live on profile
# t3-sandbox-limits, which `up` and every change rewrite from the current
# settings. Overrides live on the instance, so they outlast `up` until
# `t3-sandbox limits reset` removes them.
#
# Usage: limits.sh NAME MEMORY CPUS PRIORITY [sync | reset | KEY=VALUE...]
# MEMORY, CPUS and PRIORITY are the settings; empty means the default. No
# action shows the limits; sync only writes the profile (for create.sh).
set -euo pipefail
# incus profile create reads YAML from a non-terminal stdin, so an agent's
# open pipe would stall it.
exec </dev/null

usage="usage: t3-sandbox limits [reset] [memory=SIZE] [cpus=N|all] [priority=low|normal]"
name=${1:?usage: limits.sh NAME MEMORY CPUS PRIORITY [sync | reset | KEY=VALUE...]}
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

# Settings, with the defaults: 16 GiB is a ceiling, not a reservation, that
# leaves the host room if an agent runs away.
declare -A setting=([memory]=${1:-16GiB} [cpus]=${2:-all} [priority]=${3:-low})
shift 3
declare -A var=([memory]=T3_SANDBOX_MEMORY [cpus]=T3_SANDBOX_CPUS [priority]=T3_SANDBOX_CPU_PRIORITY)
for key in "${keys[@]}"; do
  err=$(invalid "${var[$key]}" "$key" "${setting[$key]}")
  [[ -z $err ]] || die "$err"
done

action=show reset='' wants=()
case ${1-} in
  '') ;;
  sync) action=sync ;;
  *)
    action=change
    for arg in "$@"; do
      if [[ $arg == reset ]]; then
        reset=1
      elif [[ $arg == *=* && " ${keys[*]} " == *" ${arg%%=*} "* ]]; then
        err=$(invalid "${arg%%=*}" "${arg%%=*}" "${arg#*=}")
        [[ -z $err ]] || die "$err"
        wants+=("$arg")
      else
        die "unknown argument '$arg'"$'\n'"$usage"
      fi
    done
    ;;
esac

# Our value of KEY from Incus's VALUE, the reverse of incus_value.
ours() {
  case $1 in
    memory) echo "${2:-none}" ;;
    cpus) if [[ -z $2 || $2 == "$host_cpus" ]]; then echo all; else echo "$2"; fi ;;
    priority) case $2 in '' | 100%) echo normal ;; 1%) echo low ;; *) echo "allowance $2" ;; esac ;;
  esac
}
# Incus's value of KEY for an override. Unlike the profile, which just leaves
# a key out, an override must spell out the opposite of a setting.
incus_value() {
  case $1 in
    memory) echo "$2" ;;
    cpus) if [[ $2 == all ]]; then echo "$host_cpus"; else echo "$2"; fi ;;
    # cpu.weight = this percentage (Incus's ParseCPU). 1 against the 100
    # that the host's own slices get: under contention the host gets about
    # 99% of the CPU, while an idle host leaves the sandbox all of it.
    # limits.cpu.priority alone only lowers the weight to 90.
    priority) if [[ $2 == low ]]; then echo 1%; else echo 100%; fi ;;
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

state=
if incus info "$name" >/dev/null 2>&1; then
  # CSV status comes from the API untranslated; awk reads all input, so no SIGPIPE.
  state=$(incus list --format csv --columns ns | awk -F, -v n="$name" '$1 == n { print $2 }')
elif [[ $action != sync ]]; then
  die "$name doesn't exist: run t3-sandbox up"
fi

declare -A override=() effective=()
read_config() {
  local local_cfg eff_cfg key
  local_cfg=$(incus config show "$name")
  eff_cfg=$(incus config show --expanded "$name")
  for key in "${keys[@]}"; do
    override[$key]=$(yaml_get "$local_cfg" "${incus_key[$key]}")
    effective[$key]=$(ours "$key" "$(yaml_get "$eff_cfg" "${incus_key[$key]}")")
  done
}

# Memory the sandbox can't give back: anon and shared memory (Incus gives a
# capped container no swap), kernel memory, and mapped files (the code of
# running programs, which it would page in again at once). The rest is file
# cache that the kernel drops under a lower limit. Then cache, and CPU time
# in microseconds. Read inside the sandbox, where its cgroup namespace shows
# its own cgroup at the root.
stats() {
  incus exec "$name" -- cat /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.stat /sys/fs/cgroup/cpu.stat |
    awk 'NR == 1 { cur = $1 } { s[$1] = $2 }
      END { held = cur - s["active_file"] - s["inactive_file"] + s["file_mapped"]; if (held > cur) held = cur
            print held, cur - held, s["usage_usec"] }'
}

if [[ -n $state ]]; then read_config; fi
if [[ $action == change ]]; then
  declare -A new=()
  for key in "${keys[@]}"; do
    new[$key]=
    [[ -n $reset ]] || new[$key]=${override[$key]:+$(ours "$key" "${override[$key]}")}
  done
  for want in "${wants[@]}"; do
    key=${want%%=*} value=${want#*=}
    # Asking for the setting's value drops the override, so the setting
    # applies again when it changes.
    if same "$key" "$value" "${setting[$key]}"; then new[$key]=; else new[$key]=$value; fi
  done
fi

# A memory limit below what the sandbox holds is one Incus applies anyway:
# the kernel drops cache, then kills processes in the sandbox (maybe T3 or
# an agent) until the rest fits. Refused instead, with 10% headroom so the
# programs' own files still fit in cache.
if [[ $action != show && $state == RUNNING ]]; then
  target=${setting[memory]}
  [[ $action != change || -z ${new[memory]} ]] || target=${new[memory]}
  target_bytes=$(bytes "$target")
  current_bytes=$(bytes "${effective[memory]}" || echo $((1 << 62)))
  if ((target_bytes < current_bytes)); then
    read -r held _ _ < <(stats) || die "couldn't read $name's memory use"
    need=$((held + held / 10))
    if ((target_bytes < need)); then
      die "memory=$target is below the $(human "$held") that $name's processes hold. The kernel would kill" \
        "processes in the sandbox, maybe T3 or an agent, until they fit. Pick $(((need >> 30) + 1))GiB or more, or" \
        "stop work in the sandbox first."
    fi
  fi
fi

if [[ $action == sync || $action == change ]]; then
  incus profile show t3-sandbox-limits >/dev/null 2>&1 || incus profile create t3-sandbox-limits >/dev/null
  # One edit, so the settings change together and keys turned off go away.
  {
    echo "description: Limits from t3-sandbox settings; t3-sandbox limits overrides them on the instance"
    echo "config:"
    echo "  limits.memory: \"${setting[memory]}\""
    [[ ${setting[cpus]} == all ]] || echo "  limits.cpu: \"${setting[cpus]}\""
    [[ ${setting[priority]} == normal ]] || echo "  limits.cpu.allowance: \"$(incus_value priority low)\""
  } | incus profile edit t3-sandbox-limits
fi

if [[ $action == change ]]; then
  sets=()
  for key in "${keys[@]}"; do
    if [[ -n ${new[$key]} ]]; then
      value=$(incus_value "$key" "${new[$key]}")
      [[ $value == "${override[$key]}" ]] || sets+=("${incus_key[$key]}=$value")
    elif [[ -n ${override[$key]} ]]; then
      incus config unset "$name" "${incus_key[$key]}"
    fi
  done
  ((${#sets[@]} == 0)) || incus config set "$name" "${sets[@]}"
  read_config
fi

if [[ $action == sync ]]; then
  kept=
  for key in "${keys[@]}"; do
    [[ -z ${override[$key]-} ]] || kept+=" $key=$(ours "$key" "${override[$key]}")"
  done
  [[ -z $kept ]] || echo "Overrides from t3-sandbox limits stay:$kept. t3-sandbox limits reset removes them."
  exit 0
fi

declare -A use=([memory]=stopped [cpus]='' [priority]='')
if [[ $state == RUNNING ]]; then
  start=$(date +%s%N)
  read -r _ _ cpu0 < <(stats) || die "couldn't read $name's resource use"
  sleep 1
  read -r held cache cpu1 < <(stats) || die "couldn't read $name's resource use"
  end=$(date +%s%N)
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
[[ $marks != *'*'* ]] || echo "* Set with t3-sandbox limits. t3-sandbox limits reset goes back to the setting."
[[ $marks != *'!'* ]] || echo "! The setting changed since it was applied. t3-sandbox limits reset applies it."
