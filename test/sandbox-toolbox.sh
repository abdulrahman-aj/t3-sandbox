#!/usr/bin/env bash
# Run by test/sandbox.sh as the agent user in a login shell: each toolbox
# command works (sandbox/provision*.sh) and the agent-facing config behaves.
# Lists every check that fails, with its output.
set -uo pipefail

failed=()
check() {
  local name=$1 out
  shift
  if ! out=$("$@" 2>&1 </dev/null); then
    failed+=("$name")
    printf '%s failed:\n%s\n' "$name" "$out" >&2
  fi
}
# Under HOME, where mise trusts project configs.
tmp=$(mktemp -d ~/toolbox-test.XXXXXX)
cd "$tmp" || exit 1

check file file --version
check awk-is-gawk test "$(awk 'BEGIN { print gensub(/a/, "b", "g", "aa") }' 2>&1)" = bb
check zstd sh -c 'echo hi | zstd | zstd -d'
check lsof lsof -p $$
check rsync rsync --version
check zip sh -c 'echo hi >f && zip -q z.zip f && unzip -l z.zip'
check sqlite3 sqlite3 :memory: 'select 1'
check strace strace -o /dev/null true
check psmisc pstree -p $$
check bubblewrap bwrap --version
check wget wget --version
check gnupg gpg --version
check poppler-utils pdftoppm -v
check docker-compose docker compose version
check git-lfs git lfs version
check less less --version
check netcat-openbsd sh -c 'nc -h 2>&1 | grep OpenBSD'
check iproute2 ip -brief address
check iputils-ping ping -V
check procps ps -p $$
check openssh-client ssh -V
check patch patch --version
check xxd sh -c 'echo hi | xxd'
check tzdata test -e /usr/share/zoneinfo/America/New_York
check openssl openssl version
check uv uv --version
check yq sh -c 'yq --version | grep mikefarah'

# sudo drops DEBIAN_FRONTEND, so only debconf's own setting keeps a
# package's question from waiting. A question the way a maintainer script
# asks it (dpkg-reconfigure would ignore the setting), in a terminal, where
# debconf would show a dialog, with input that stays open, so a dialog waits
# until the timeout.
printf '%s\n' '#!/bin/sh' '. /usr/share/debconf/confmodule' 'db_fset tzdata/Areas seen false' \
  'db_input critical tzdata/Areas || true' 'db_go' >ask
chmod +x ask
ask() {
  TERM=xterm timeout 120 script -qec "sudo $PWD/ask" /dev/null < <(sleep 150 2>/dev/null)
}
check debconf-noninteractive ask
check nix-trusted-users sh -c 'nix config show trusted-users | grep -w agent'
check nix-daemon-trusts-agent sh -c "nix store info --json | jq -e '.trusted == true or .trusted == 1'"
mkdir trust && printf '[env]\nTOOLBOX_TRUST_PROBE = "1"\n' >trust/mise.toml
check mise-trusts-home sh -c 'cd trust && mise env | grep TOOLBOX_TRUST_PROBE'
# System-wide LFS: a new repo stores tracked files in LFS with no per-user
# setup. Then provisioning's install must succeed when it runs again.
lfs() (
  git init -q lfs && cd lfs && git lfs track '*.bin' && head -c 1000 /dev/urandom >a.bin &&
    git add . && git -c user.name=t -c user.email=t@t.invalid commit -qm t && git lfs ls-files | grep a.bin
)
check git-lfs-system lfs
check git-lfs-reinstall sudo git lfs install --system

# Each agent harness gets the sandbox note (sandbox/AGENTS.md) on top of its
# user's instructions. Codex and OpenCode show what they loaded without a
# login; Claude and agy can't, so their files must be the note.
note=/etc/t3-sandbox/AGENTS.md
# Not grep -q: pipefail would report the SIGPIPE it leaves codex.
codex_note() { codex debug prompt-input | grep -F "$(head -n1 "$note")" >/dev/null; }
check note-codex codex_note
opencode_note() { opencode debug config | jq -e --arg n "$note" '[.. | strings] | index($n)'; }
check note-opencode opencode_note
check note-claude cmp /etc/claude-code/CLAUDE.md "$note"
check note-agy cmp ~/.gemini/GEMINI.md "$note"
# A home ($1) whose GEMINI.md links to the user's own, with mode $2.
agy_home() {
  mkdir -p "$1/.gemini" "$1/config" && echo 'my own rule' >"$1/config/GEMINI.md" &&
    chmod "$2" "$1/config/GEMINI.md" && ln -s ../config/GEMINI.md "$1/.gemini/GEMINI.md"
}
agy_note() { HOME=$1 bash /usr/local/share/t3-sandbox/agy-note.sh; }
# A GEMINI.md the user has keeps its text, stays a link, and holds the note
# once however often provisioning runs.
agy_keeps_own() {
  local h=$tmp/agy-own
  agy_home "$h" 0644 && agy_note "$h" && agy_note "$h" && [[ -L $h/.gemini/GEMINI.md ]] &&
    grep -qx 'my own rule' "$h/config/GEMINI.md" &&
    [[ $(grep -cxF "$(head -n1 "$note")" "$h/config/GEMINI.md") == 1 ]]
}
check note-agy-own-gemini agy_keeps_own
# A read-only one (a home-manager dotfile, say) is left as it is, and
# provisioning goes on.
agy_read_only() {
  local h=$tmp/agy-ro
  agy_home "$h" 0444 && agy_note "$h" && [[ $(<"$h/config/GEMINI.md") == 'my own rule' ]]
}
check note-agy-read-only agy_read_only

cd ~ && rm -rf "$tmp"
if ((${#failed[@]})); then
  echo "toolbox checks failed: ${failed[*]}" >&2
  exit 1
fi
echo toolbox-ok
