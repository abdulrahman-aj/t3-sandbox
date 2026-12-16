# shellcheck shell=bash
# Sourced, not run, by test/sandbox.sh in each shell it checks, so it reads
# that shell's own PATH: the agent's tools resolve and no entry repeats.
# $1 names the shell.
t3s_missing=
for t3s_tool in heavy node uv nix claude; do
  command -v "$t3s_tool" >/dev/null 2>&1 || t3s_missing="$t3s_missing $t3s_tool"
done
t3s_repeated=$(printf '%s\n' "$PATH" | tr : '\n' | sort | uniq -d | tr '\n' ' ')
if [ -z "$t3s_missing$t3s_repeated" ]; then
  echo "PATH-OK $1"
else
  echo "PATH-FAIL $1: missing:$t3s_missing repeated: $t3s_repeated PATH=$PATH"
fi
