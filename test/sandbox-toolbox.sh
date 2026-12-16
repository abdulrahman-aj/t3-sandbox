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
check heavy heavy --help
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

# Every agent is told it's in the sandbox: the note (sandbox/AGENTS.md)
# reaches Claude, Codex and OpenCode on top of their user's instructions, and
# the t3-sandbox skill is in every harness's skills folder (link-skills.sh).
# The check is doctor's own (sandbox/agents-told.sh).
told=/usr/local/share/t3-sandbox/agents-told.sh
# OpenCode commands at once all work, as when T3's provider and doctor's
# checks run together: provisioning created OpenCode's database first, and
# two processes creating it at once kill one of them.
opencode_together() {
  local pids=() pid rc=0
  for _ in 1 2 3 4 5 6; do
    opencode debug config --standalone >/dev/null &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do wait "$pid" || rc=1; done
  return $rc
}
check opencode-together opencode_together
check agents-told bash "$told" claude,codex,opencode,agy
# Also when OpenCode's shared background service can't start, here because
# another program holds its port, which the check doesn't depend on. Against
# a control, so the case is real: a command that goes through that service
# fails.
opencode_service_down() {
  local pid rc=0
  python3 -c 'import socket, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen()
print(s.getsockname()[1], flush=True); time.sleep(600)' >"$tmp/port" &
  pid=$!
  timeout 10 sh -c "until [ -s '$tmp/port' ]; do sleep 0.1; done" &&
    opencode service stop >/dev/null 2>&1 &&
    opencode service set port "$(cat "$tmp/port")" >/dev/null || rc=1
  if ((rc == 0)) && opencode debug config >/dev/null 2>&1; then
    echo "opencode debug config worked though its service's port was taken" >&2
    rc=1
  fi
  ((rc == 0)) && { bash "$told" opencode || rc=1; }
  opencode service unset port >/dev/null 2>&1
  kill "$pid"
  return $rc
}
check agents-told-without-opencode-service opencode_service_down
# And it says so when a user's config undoes that: a developer_instructions
# of theirs replaces Codex's note, and a skills folder linked as a whole gets
# no skill. Each against a control that differs only in that, so a failure
# for another reason (codex not running, say) doesn't count.
codex_untold() {
  local h=$tmp/codex-home
  mkdir -p "$h" && printf 'model = "x"\n' >"$h/config.toml" && CODEX_HOME=$h bash "$told" codex || return
  # Codex must still render the prompt, with the override in it, for the
  # check's failure to count. Not grep -q: pipefail and SIGPIPE.
  printf "developer_instructions = 'mine-override'\n" >>"$h/config.toml" &&
    CODEX_HOME=$h codex debug prompt-input | grep -F mine-override >/dev/null &&
    ! CODEX_HOME=$h bash "$told" codex
}
check codex-untold codex_untold
agy_untold() {
  local h=$tmp/linked-home
  mkdir -p "$h/dotfiles/gemini/config/skills" && ln -s dotfiles/gemini "$h/.gemini" &&
    HOME=$h bash /usr/local/share/t3-sandbox/link-skills.sh 2>/dev/null || return
  HOME=$h bash "$told" agy && return 1
  rm "$h/.gemini" && HOME=$h bash /usr/local/share/t3-sandbox/link-skills.sh 2>/dev/null && HOME=$h bash "$told" agy
}
check agy-untold agy_untold
# Other machines can link the sandbox (provision-user.sh).
check linked-environments jq -e '.linkedEnvironmentsEnabled == true' ~/.t3/userdata/settings.json
# The skill's description, which agy reads the rules from, fits the 1,024
# characters skill specs allow.
skills=/usr/local/share/t3-sandbox/skills
skill_description() {
  local desc
  desc=$(sed -n 's/^description: //p' "$skills/t3-sandbox/SKILL.md")
  [[ -n $desc ]] && ((${#desc} <= 1024))
}
check skill-description skill_description
# In a home with the user's own skills: their t3-sandbox folder stays as it
# is, a stale link into our tree goes, a link elsewhere stays (even one whose
# text starts with our tree's path but leads out of it), nothing lands
# in a dotfiles tree that ~/.config/opencode links to, and the other folders
# get the skill.
skills_respect_user() {
  local h=$tmp/skills-home own before
  own=$h/.agents/skills/t3-sandbox/SKILL.md
  mkdir -p "${own%/*}" "$h/.claude/skills" "$h/elsewhere/mine" "$h/dotfiles/opencode" "$h/.config" &&
    echo 'my own' >"$own" || return
  ln -s "$skills/gone" "$h/.claude/skills/gone" && ln -s "$h/elsewhere/mine" "$h/.claude/skills/mine" &&
    ln -s "$skills/../../../../..$h/elsewhere/mine" "$h/.claude/skills/out" &&
    ln -s ../dotfiles/opencode "$h/.config/opencode" || return
  before=$(stat -c '%i %s %y' "$own") || return
  HOME=$h bash /usr/local/share/t3-sandbox/link-skills.sh || return
  [[ $(stat -c '%i %s %y' "$own") == "$before" && ! -L ${own%/*} ]] &&
    [[ ! -e $h/.claude/skills/gone && ! -L $h/.claude/skills/gone ]] &&
    [[ $(readlink "$h/.claude/skills/mine") == "$h/elsewhere/mine" && -L $h/.claude/skills/out ]] &&
    [[ -z $(ls -A "$h/dotfiles/opencode") ]] &&
    [[ -f $h/.claude/skills/t3-sandbox/SKILL.md && -f $h/.gemini/config/skills/t3-sandbox/SKILL.md ]]
}
check skills-respect-user skills_respect_user

cd ~ && rm -rf "$tmp"
if ((${#failed[@]})); then
  echo "toolbox checks failed: ${failed[*]}" >&2
  exit 1
fi
echo toolbox-ok
