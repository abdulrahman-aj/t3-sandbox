#!/usr/bin/env bash
# Check that each agent is still told it's in the sandbox: the note
# (sandbox/AGENTS.md) reaches its prompt and the t3-sandbox skill is in its
# skills folder. Run as the agent user by host/doctor.sh, which pipes it in
# so a sandbox set up before this script existed is checked too.
#
# Why doctor checks this: the user's agent-config or dotfiles can undo it
# later, and nothing else would say so. A developer_instructions in
# ~/.codex/config.toml replaces the note in /etc/codex (OpenCode and Claude
# combine theirs); a skills folder linked as a whole makes link-skills.sh
# skip it; a skill of the user's named t3-sandbox wins over ours. For agy the
# skill is the only way the rules arrive (link-skills.sh says why).
#
# Usage: agents-told.sh AGENTS [FIX]  (AGENTS comma-separated; FIX goes
# before each `t3-sandbox up`, as doctor's own fixes carry a non-default
# T3_SANDBOX_NAME. Prints a line per agent, exits 1 if any isn't told.)
set -uo pipefail

note=/etc/t3-sandbox/AGENTS.md
skills=/usr/local/share/t3-sandbox/skills
up="${2:-}t3-sandbox up"
# Empty if the note is gone, which then fails every note check below rather
# than matching everything.
marker=$(head -n1 "$note" 2>/dev/null)
failed=0

# Sets why and how when the skill isn't working in folder $1.
skill() {
  local d=$1 shown=${1/#$HOME/\~} link=$1/t3-sandbox
  # Judged by where it resolves, as link-skills.sh judges ours, and by the
  # skill being there, since a link can outlive its target.
  [[ $(realpath -m "$link") == "$(realpath -m "$skills/t3-sandbox")" && -f $link/SKILL.md ]] && return 0
  # First, as link-skills.sh checks it first: until this is fixed, `up`
  # changes nothing in the folder, whatever is in it. Compared below a
  # resolved HOME, as link-skills.sh does, so a home that is itself a link
  # doesn't count.
  if [[ $(realpath -m "$d") != "$(realpath -m "$HOME")${d#"$HOME"}" ]]; then
    why="$shown is reached through a link into your own files, so up doesn't add the skill there"
    how="link your skills into $shown one by one instead of linking it or a folder above it, then $up"
  # Anything but a link into our tree is the user's, as link-skills.sh
  # decides; it replaces a link of ours, broken or not.
  elif [[ -e $link || -L $link ]] && ! [[ -L $link && $(realpath -m "$link") == "$(realpath -m "$skills")"/* ]]; then
    why="$shown/t3-sandbox is your own skill, which replaces the sandbox's"
    how="rename yours, then $up"
  else
    why="the t3-sandbox skill isn't in $shown"
    how=$up
  fi
  return 1
}

IFS=, read -ra agents <<<"${1:?usage: agents-told.sh AGENTS [FIX]}"
for agent in "${agents[@]}"; do
  why='' how=''
  case $agent in
    claude)
      label=Claude
      if ! cmp -s /etc/claude-code/CLAUDE.md "$note"; then
        why="/etc/claude-code/CLAUDE.md isn't the sandbox note" how=$up
      else
        skill ~/.claude/skills
      fi
      ;;
    codex)
      label=Codex
      # Not grep -q: pipefail would report the SIGPIPE it leaves codex.
      if ! { [[ -n $marker ]] && codex debug prompt-input 2>/dev/null | grep -F -- "$marker" >/dev/null; }; then
        why="Codex's prompt lacks the sandbox note"
        how="move developer_instructions out of ~/.codex/config.toml (into ~/.codex/AGENTS.md), or $up"
      else
        skill ~/.agents/skills
      fi
      ;;
    opencode)
      label=OpenCode
      # --standalone runs a private server for this one command. Otherwise
      # OpenCode 2.x routes it through its shared background service, which
      # it starts on first use on a fixed local port and leaves running: the
      # check would fail whenever that service can't start or answer (its
      # port taken, say), and doctor would leave a server behind.
      # OpenCode's own error goes into the reason, so a failure says why:
      # the first error in its logs, where a server that died at startup
      # says what killed it, or else all it printed.
      err=$(mktemp)
      if ! config=$(OPENCODE_PRINT_LOGS=1 opencode debug config --standalone 2>"$err"); then
        # An OpenCode from before --standalone (2.2) prints its usage, which
        # wouldn't say so; up updates it.
        if ! opencode debug config --help 2>&1 | grep -F -- --standalone >/dev/null; then
          why="OpenCode $(opencode --version 2>/dev/null | sed "s/^opencode v//") is too old for this check, which needs 2.2 or later" how=$up
        else
          reason=$(grep -m1 'level=ERROR' "$err" || cat "$err")
          why="opencode debug config failed: $(tr -s '[:space:]' ' ' <<<"$reason" | sed 's/^ //; s/ $//' | cut -c1-800)" how=$up
        fi
      elif ! { [[ -n $marker ]] && jq -e --arg n "$note" '[.. | strings] | index($n)' <<<"$config" >/dev/null 2>&1; }; then
        why="OpenCode's config lacks the sandbox note" how=$up
      else
        skill ~/.config/opencode/skills
      fi
      rm -f "$err"
      ;;
    agy)
      label=Antigravity
      skill ~/.gemini/config/skills
      ;;
    # A typo that `up` would have rejected; doctor doesn't check names.
    *) continue ;;
  esac
  if [[ -z $why ]]; then
    echo "ok    $label is told it's in the sandbox"
  else
    echo "FAIL  $label isn't told it's in the sandbox: $why  ->  $how"
    failed=1
  fi
done
exit $failed
