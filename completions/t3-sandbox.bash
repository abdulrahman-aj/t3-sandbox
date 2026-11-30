# bash completion for t3-sandbox. Commands come from `t3-sandbox help`, so
# they can't drift from the CLI.
_t3_sandbox() {
  local cur=${COMP_WORDS[COMP_CWORD]}
  COMPREPLY=()
  if ((COMP_CWORD == 1)); then
    mapfile -t COMPREPLY < <(compgen -W "$(t3-sandbox help 2>/dev/null | awk '/^  [a-z]/ { print $1 }')" -- "$cur")
  elif ((COMP_CWORD == 2)) && [[ ${COMP_WORDS[1]} == restore ]]; then
    # Same default sandbox name as bin/t3-sandbox.
    local name=${T3_SANDBOX_NAME:-$(uname -n | cut -d. -f1)-sandbox}
    mapfile -t COMPREPLY < <(compgen -W "$(incus snapshot list "$name" -f csv -c n 2>/dev/null)" -- "$cur")
  fi
}
complete -F _t3_sandbox t3-sandbox
