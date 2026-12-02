#!/usr/bin/env bash
# The sandbox note (provision.sh) for agy, as the agent user. agy combines
# GEMINI.md with AGENTS.md in its home, and T3 runs it with a private home
# that links in only those two files from ~/.gemini (not its rules folder).
# Personal instructions go in AGENTS.md (agent-config puts them there), and
# GEMINI.md becomes a link to the note. A GEMINI.md that's already there is
# the user's and stays untouched: agy has no imports, so adding the note
# would mean editing it. Run by provision-user.sh and,
# after agent-config's install, by host/connect.sh. The note is optional, so
# nothing here fails provisioning.
# Usage: agy-note.sh [NOTE] (default: /etc/t3-sandbox/AGENTS.md)
set -uo pipefail

note=${1:-/etc/t3-sandbox/AGENTS.md}
gemini=~/.gemini/GEMINI.md

[[ $(readlink "$gemini") == "$note" ]] && exit 0
if [[ -e $gemini || -L $gemini ]]; then
  printf "Didn't add the sandbox note for agy, since %s is yours. To add it yourself: cat %q >>%q\n" \
    "$gemini" "$note" "$gemini" >&2
  exit 0
fi
{ mkdir -p ~/.gemini && ln -s "$note" "$gemini"; } 2>/dev/null ||
  echo "Didn't add the sandbox note for agy: can't create $gemini" >&2
