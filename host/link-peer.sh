#!/usr/bin/env bash
# Used by link.sh on the leaf and as a fixed Bash command inside sandboxes.
set -o pipefail
cli=$HOME/.local/bin/t3

list_links() { timeout 30 "$cli" environment list --json </dev/null; }

reachable() {
  jq -e --arg url "${1%/}" '
    any(.[]; .status == "reachable" and any(.urls[]; sub("/$"; "") == $url))
  ' <<<"$2" >/dev/null 2>&1
}

apply_link() {
  # The CLI prints failure details which can come from the peer. Keep pairing
  # credentials on stdin and out of the journal even if the peer reflects them.
  printf '%s %s\n' "$1" "$2" | timeout 30 "$cli" environment link --access full-access --from - >/dev/null 2>&1
}

prune_links() {
  local links ids id
  # An expired link can be renewed in place. Read it again so we don't remove
  # a renewed row, or remove anything when no replacement actually answered.
  links=$(list_links 2>/dev/null) && reachable "$1" "$links" || return 0
  ids=$(jq -r --arg url "${1%/}" '
    .[] | select(.status != "reachable" and any(.urls[]; sub("/$"; "") == $url)) |
    .environmentId | select(type == "string" and length > 0 and (test("[[:cntrl:]]") | not))
  ' <<<"$links") || return 0
  while IFS= read -r id; do
    [[ -n $id ]] || continue
    timeout 30 "$cli" environment unlink -- "$id" </dev/null >/dev/null 2>&1 || true
  done <<<"$ids"
}

mesh_probe() {
  local links dns
  links=$(list_links) || return
  jq -e 'type == "array"' <<<"$links" >/dev/null || return
  while IFS= read -r dns; do
    [[ -n $dns ]] || continue
    reachable "https://$dns/" "$links" && continue
    # shellcheck disable=SC2016 # DNS name is an argument to the inner Bash.
    if timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/443"' bash "$dns" 2>/dev/null; then
      printf '%s\n' "$dns"
    fi
  done
}
