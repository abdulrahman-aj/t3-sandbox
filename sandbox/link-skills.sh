#!/usr/bin/env bash
# Link the sandbox's skills (sandbox/skills/) into every agent harness's user
# skills folder. Runs as the agent user, from provision-user.sh and, after
# agent-config's install, from host/connect.sh. Modeled on Omarchy's
# omarchy-agent-skills-link.
#
# Why the rules live in two places: the sandbox note (sandbox/AGENTS.md) goes
# into each harness's system instructions in /etc (provision.sh), which carry
# instruction-level authority for Claude, Codex and OpenCode. agy has no such
# system slot, and T3 runs it with a private home that links in only
# ~/.gemini/config/skills (plus the user's AGENTS.md and GEMINI.md). So the
# t3-sandbox skill's description repeats the core rules, which agy reads with
# every skill list, and its body holds the how-tos for every harness.
#
# Why nothing writes the user's instruction files: ~/.gemini/GEMINI.md,
# AGENTS.md and the like belong to the user's agent-config or dotfiles. Taking
# them over clashes with those, and skipping them when they exist leaves one
# agent silently without the rules, behaving differently from the others.
# Skills are separate folders, so ours sit beside the user's.
#
# Which links are ours: a same-name entry of the user's (a folder, or a link
# anywhere else) wins and is left alone. Only links into this tree are
# replaced, or pruned when this tree no longer has that skill. A skills
# folder reached through a link is skipped, for the same reason.
#
# A new harness: add its user skills folder to the list below, and, if it has
# a system instruction file, have provision.sh put the note there too.
set -euo pipefail

skills=/usr/local/share/t3-sandbox/skills
dirs=(
  ~/.claude/skills # Claude
  ~/.agents/skills # Codex
  ~/.config/opencode/skills # OpenCode
  ~/.gemini/config/skills # agy
)

home=$(realpath "$HOME")
# Judged by where a link resolves, not its text, which `..` can lead astray.
ours() { [[ -L $1 && $(realpath -m "$1") == "$(realpath -m "$skills")"/* ]]; }
for dir in "${dirs[@]}"; do
  # A folder reached through a link, itself or a parent such as ~/.gemini
  # (stow folds folders, dotfiles link them), is in the user's tree, which a
  # link of ours would land in.
  if [[ $(realpath -m "$dir") != "$home/${dir#"$HOME"/}" ]]; then
    echo "Didn't link the sandbox's skills into $dir, which is a link to $(realpath -m "$dir")" >&2
    continue
  fi
  mkdir -p "$dir"
  for link in "$dir"/*; do
    if ours "$link" && [[ ! -d $skills/${link##*/} ]]; then
      rm "$link"
    fi
  done
  for skill in "$skills"/*/; do
    [[ -d $skill ]] || continue
    skill=${skill%/}
    link=$dir/${skill##*/}
    if [[ ! -e $link && ! -L $link ]] || ours "$link"; then
      ln -sfn "$skill" "$link"
    fi
  done
done
