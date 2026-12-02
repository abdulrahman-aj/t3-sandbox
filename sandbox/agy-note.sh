#!/usr/bin/env bash
# The sandbox note (provision.sh) for agy, as the agent user. agy combines
# GEMINI.md with AGENTS.md in its home, and T3 runs it with a private home
# that links in only those two files from ~/.gemini (not its rules folder).
# agy has no imports, so a GEMINI.md the user already has (from agent-config,
# say) gets the note as a marked block, rewritten on each run; otherwise
# GEMINI.md is a link to the note. Run by provision-user.sh and, after
# agent-config's install, by host/connect.sh.
# Usage: agy-note.sh [NOTE] (default: /etc/t3-sandbox/AGENTS.md)
set -euo pipefail

note=${1:-/etc/t3-sandbox/AGENTS.md}
gemini=~/.gemini/GEMINI.md
begin='<!-- t3-sandbox: the sandbox note, rewritten by each t3-sandbox up -->'
end='<!-- end of the t3-sandbox note -->'

if [[ $(readlink "$gemini") == "$note" ]] || [[ ! -e $gemini && ! -L $gemini ]]; then
  mkdir -p ~/.gemini
  ln -sfn "$note" "$gemini"
  exit 0
fi
# A broken link: writing through it would create a file wherever it points.
[[ -e $gemini ]] || { echo "$gemini is a broken link, so agy won't see $note" >&2; exit 0; }
# Written through, so a link to the user's file stays a link.
{
  awk -v b="$begin" -v e="$end" '$0 == b { skip = 1 } !skip { print } $0 == e { skip = 0 }' "$gemini"
  printf '%s\n' "$begin"
  cat "$note"
  printf '%s\n' "$end"
} >"$gemini.t3-sandbox"
cat "$gemini.t3-sandbox" >"$gemini"
rm "$gemini.t3-sandbox"
