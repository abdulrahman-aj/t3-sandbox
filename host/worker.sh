#!/usr/bin/env bash
# First-up choice, saved override and tag checks shared by up and doctor.

portable_chassis() {
  local chassis
  chassis=$(hostnamectl chassis 2>/dev/null) || chassis=
  case $chassis in
    laptop | notebook | convertible | tablet | handset) return 0 ;;
    desktop | server | tower | mini-pc | stick | vm | container | embedded | watch) return 1 ;;
  esac
  case $(cat /sys/class/dmi/id/chassis_type 2>/dev/null) in
    8 | 9 | 10 | 11 | 14 | 30 | 31 | 32) return 0 ;;
    *) return 1 ;;
  esac
}

prompt_worker() {
  local default=yes choices=Y/n answer
  if portable_chassis; then default=no choices=y/N; fi
  while IFS= read -r -p "Accept heavy jobs from your other machines? [$choices] " answer; do
    case ${answer,,} in
      '') echo "worker=$default" ;;
      y | yes) echo worker=yes ;;
      n | no) echo worker=no ;;
      *) echo "t3-sandbox: enter yes or no" >&2; continue ;;
    esac
    break
  done
}

worker_value() {
  case $1 in
    yes | no) printf '%s\n' "$1" ;;
    *) echo "t3-sandbox: $2 must be yes or no" >&2; return 1 ;;
  esac
}

effective_worker() {
  local override
  override=$(incus config get "$1" user.t3-sandbox.worker </dev/null) || return
  if [[ -n $override ]]; then
    worker_value "$override" user.t3-sandbox.worker
  else
    worker_value "${2:-no}" T3_SANDBOX_WORKER
  fi
}

worker_tags() {
  local worker
  worker=$(effective_worker "$@") || return
  if [[ $worker == yes ]]; then
    echo tag:t3-sandbox,tag:t3-sandbox-worker
  else
    echo tag:t3-sandbox
  fi
}

# jq runs inside the sandbox, so these checks work without jq on the host.
# shellcheck disable=SC2016 # expanded by the sandbox's shell
ts_jq() {
  local name=$1
  shift
  incus exec "$name" -- sh -c 'tailscale status --json | jq "$@"' sh "$@"
}

# Compare sets so ordering in the netmap does not matter.
# shellcheck disable=SC2016 # jq variable
tags_match() {
  ts_jq "$1" -e --arg tags "$2" '(.Self.Tags // [] | unique) == ($tags | split(",") | unique)'
}

# shellcheck disable=SC2034 # read by connect and doctor
tag_fix="Edit this device's tags in the Tailscale admin console. This needs no reauthentication."
