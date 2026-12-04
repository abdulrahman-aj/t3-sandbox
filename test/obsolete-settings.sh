#!/usr/bin/env bash
# Old checkout settings should produce a removal notice and allow commands to run.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
XDG_CONFIG_HOME=$(mktemp -d)
export XDG_CONFIG_HOME
trap 'rm -rf -- "$XDG_CONFIG_HOME"' EXIT
mkdir -p "$XDG_CONFIG_HOME/t3-sandbox"
for key in T3_SANDBOX_VMS T3_SANDBOX_SSH T3_SANDBOX_MESH; do
  printf '%s=1\n' "$key" >"$XDG_CONFIG_HOME/t3-sandbox/config"
  out=$(bash "$repo/bin/t3-sandbox" version 2>&1 >/dev/null)
  if [[ $out != *"$key"* || $out != *'no longer needed'* || $out == *$'\n'* ]]; then
    echo "FAIL $key did not get a one-line removal notice" >&2
    exit 1
  fi
done
