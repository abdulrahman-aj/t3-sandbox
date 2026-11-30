# bash completion for t3-sandbox. Commands come from `t3-sandbox help`, so
# they follow the commands it lists.
_t3_sandbox() {
  local cur=${COMP_WORDS[COMP_CWORD]}
  COMPREPLY=()
  if ((COMP_CWORD == 1)); then
    mapfile -t COMPREPLY < <(compgen -W "$(t3-sandbox help 2>/dev/null | awk '/^  [a-z]/ { print $1 }')" -- "$cur")
  elif ((COMP_CWORD == 2)) && [[ ${COMP_WORDS[1]} == restore ]]; then
    # Same default sandbox name as bin/t3-sandbox.
    local name=${T3_SANDBOX_NAME:-$(uname -n | cut -d. -f1)-sandbox} snap
    # Matched literally and inserted quoted: a snapshot name may hold shell
    # syntax, which compgen -W would expand. The awk undoes CSV quoting.
    # A typed prefix with punctuation or escapes won't match (bash splits words
    # at : and =); undoing that needs bash-completion's version-specific API.
    while IFS= read -r snap; do
      [[ $snap == "$cur"* ]] && COMPREPLY+=("$(printf %q "$snap")")
    done < <(incus snapshot list "$name" -f csv -c n 2>/dev/null |
      awk '{ if (sub(/^"/, "")) { sub(/"$/, ""); gsub(/""/, "\"") } print }')
  fi
}
complete -F _t3_sandbox t3-sandbox
