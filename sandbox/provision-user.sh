#!/usr/bin/env bash
# Agent tooling inside the sandbox. Runs as the agent user; idempotent.
set -euo pipefail

if [[ ! -x ~/.local/bin/mise ]]; then
  curl -fsSL https://mise.run | sh
fi
# Shims rather than `mise activate`, so non-interactive shells (agent tool
# calls, the T3 service) find the CLIs too. Same approach as dotfiles.
# shellcheck disable=SC2016 # written literally for .profile to evaluate
line='export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"'
grep -qxF "$line" ~/.profile || echo "$line" >>~/.profile
export PATH=~/.local/bin:~/.local/share/mise/shims:$PATH

# The same harnesses as the dotfiles setup. Agents can add more with
# `mise use -g`.
mise use -g node@lts claude codex agy opencode

command -v t3 >/dev/null || npx -y t3@latest install

# Chrome libraries and sandbox permission for T3's built-in headless browser,
# which agents use for browser tasks. Needs root; HOME locates T3's runtime.
sudo --preserve-env=HOME ~/.local/bin/t3 browser setup

# The sandbox note (see provision.sh) for OpenCode, as an extra instructions
# file, and for agy, which reads GEMINI.md beside agent-config's AGENTS.md.
# Neither is touched if it's someone else's, such as an agent-config link.
note=/etc/t3-sandbox/AGENTS.md
oc=~/.config/opencode/opencode.json
mkdir -p ~/.config/opencode ~/.gemini
if [[ -L $oc ]]; then
  echo "skipped: $oc is a link; add $note to its instructions yourself" >&2
else
  [[ -e $oc ]] || echo '{}' >"$oc"
  # OpenCode accepts comments, which jq doesn't: skip rather than fail setup.
  if jq --arg n "$note" '.instructions = ((.instructions // []) - [$n] + [$n])' "$oc" >"$oc.tmp" 2>/dev/null; then
    mv "$oc.tmp" "$oc"
  else
    rm -f "$oc.tmp"
    echo "skipped: $oc isn't plain JSON; add $note to its instructions yourself" >&2
  fi
fi
gm=~/.gemini/GEMINI.md
if [[ ! -e $gm || $(readlink "$gm") == "$note" ]]; then
  ln -sfn "$note" "$gm"
else
  echo "skipped: $gm exists; the sandbox note isn't in agy's rules" >&2
fi
