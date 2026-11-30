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

# The sandbox note (see provision.sh) for agy, which combines every file in
# its rules folder with the rest of its rules; a rule file needs frontmatter.
mkdir -p ~/.gemini/config/rules
{
  printf -- '---\ntrigger: always_on\n---\n\n'
  cat /etc/t3-sandbox/AGENTS.md
} >~/.gemini/config/rules/t3-sandbox.md
