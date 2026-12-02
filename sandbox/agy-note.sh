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

# The note is optional, so nothing here fails provisioning: a file it can't
# write (a read-only dotfile, say) is left untouched.
skip() { echo "Didn't add the sandbox note for agy: $1" >&2; exit 0; }

if [[ $(readlink "$gemini") == "$note" ]] || [[ ! -e $gemini && ! -L $gemini ]]; then
  { mkdir -p ~/.gemini && ln -sfn "$note" "$gemini"; } 2>/dev/null || skip "can't create $gemini"
  exit 0
fi
# A broken link: writing through it would create a file wherever it points.
[[ -e $gemini ]] || skip "$gemini is a broken link"
[[ -w $gemini ]] || skip "$gemini isn't writable"
# Read in full first, since writing truncates the file. Written through, so
# a link to the user's file stays a link.
content=$(
  awk -v b="$begin" -v e="$end" '$0 == b { skip = 1 } !skip { print } $0 == e { skip = 0 }' "$gemini"
  printf '%s\n' "$begin"
  cat "$note"
  printf '%s\n' "$end"
)
printf '%s\n' "$content" >"$gemini"
