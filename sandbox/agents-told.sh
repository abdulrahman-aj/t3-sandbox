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
# Usage: agents-told.sh AGENTS  (comma-separated; prints a line per agent,
# exits 1 if any isn't told)
set -uo pipefail

note=/etc/t3-sandbox/AGENTS.md
skills=/usr/local/share/t3-sandbox/skills
failed=0

# Sets why and how when the skill isn't ours in folder $1.
skill() {
  local d=$1 shown=${1/#$HOME/\~}
  # Judged by where it resolves, as link-skills.sh judges ours.
  [[ $(realpath -m "$d/t3-sandbox") == "$(realpath -m "$skills/t3-sandbox")" ]] && return 0
  if [[ -e $d/t3-sandbox || -L $d/t3-sandbox ]]; then
    why="$shown/t3-sandbox is your own skill, which replaces the sandbox's"
    how="rename yours, then t3-sandbox up"
  # Compared below a resolved HOME, as link-skills.sh does, so a home that is
  # itself a link doesn't count.
  elif [[ $(realpath -m "$d") != "$(realpath -m "$HOME")${d#"$HOME"}" ]]; then
    why="$shown is reached through a link into your own files, so up doesn't add the skill there"
    how="link your skills into $shown one by one instead of linking it or a folder above it, then t3-sandbox up"
  else
    why="the t3-sandbox skill isn't in $shown"
    how="t3-sandbox up"
  fi
  return 1
}

IFS=, read -ra agents <<<"${1:?usage: agents-told.sh AGENTS}"
for agent in "${agents[@]}"; do
  why='' how=''
  case $agent in
    claude)
      label=Claude
      if ! cmp -s /etc/claude-code/CLAUDE.md "$note"; then
        why="/etc/claude-code/CLAUDE.md isn't the sandbox note" how="t3-sandbox up"
      else
        skill ~/.claude/skills
      fi
      ;;
    codex)
      label=Codex
      # Not grep -q: pipefail would report the SIGPIPE it leaves codex.
      if ! codex debug prompt-input 2>/dev/null | grep -F "$(head -n1 "$note")" >/dev/null; then
        why="Codex's prompt lacks the sandbox note"
        how="move developer_instructions out of ~/.codex/config.toml (into ~/.codex/AGENTS.md), or t3-sandbox up"
      else
        skill ~/.agents/skills
      fi
      ;;
    opencode)
      label=OpenCode
      if ! opencode debug config 2>/dev/null | jq -e --arg n "$note" '[.. | strings] | index($n)' >/dev/null 2>&1; then
        why="OpenCode's config lacks the sandbox note" how="t3-sandbox up"
      else
        skill ~/.config/opencode/skills
      fi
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
