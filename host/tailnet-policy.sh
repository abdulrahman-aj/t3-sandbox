#!/usr/bin/env bash
# Print tailnet-policy.md with LOGIN filled into its policy's JSON lines
# (the ones starting {"src" or {"action"), so the text explaining YOUR_LOGIN still reads
# right.
# The login comes from inside the sandbox, so it's data, never program text:
# a quoted bash replacement, with control characters dropped so it can't
# split lines or reach the terminal as escape sequences. Without a login
# (a device never logged in), YOUR_LOGIN stays for the user to replace.
# Usage: tailnet-policy.sh [LOGIN]
set -euo pipefail

login=${1:-}
login=${login//[[:cntrl:]]/}
while IFS= read -r line || [[ -n $line ]]; do
  [[ -n $login && $line =~ ^[[:space:]]*\{\"(src|action)\" ]] && line=${line//YOUR_LOGIN/"$login"}
  printf '%s\n' "$line"
done <"$(dirname "$0")/tailnet-policy.md"
