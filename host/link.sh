#!/usr/bin/env bash
# Link this T3 to online sandboxes, then use it to pair sandboxes that can reach each other.
set -euo pipefail
dir=$(dirname "$0")
# shellcheck source=host/link-peer.sh
source "$dir/link-peer.sh"

skip() { echo "$*"; exit 0; }
if ! cli=$(command -v t3); then
  cli=$HOME/.t3/bin/t3
  [[ -x $cli ]] || cli=$HOME/.local/bin/t3
  [[ -x $cli ]] || exit 0
fi
export T3CODE_HOME="$HOME/.t3"
runtime=$T3CODE_HOME/userdata/server-runtime.json
pid=$(jq -er '.pid | select(type == "number" and . > 1 and . == floor)' "$runtime" 2>/dev/null) &&
  kill -0 "$pid" 2>/dev/null || exit 0
origin=$(jq -er '.origin | select(type == "string" and test("^https?://"))' "$runtime" 2>/dev/null) || exit 0
if ! curl --disable -fsS --noproxy '*' --max-time 5 "${origin%/}/.well-known/t3/environment" 2>/dev/null |
  jq -e '.environmentId | type == "string"' >/dev/null 2>&1; then
  exit 0
fi
jq -e '.linkedEnvironmentsEnabled == true' "$T3CODE_HOME/userdata/settings.json" >/dev/null 2>&1 ||
  skip "Linked environments is off. Turn it on in T3 under Settings → Labs."

# Validate one JSON value at a time, before it can introduce a line into the peer list.
status=$(timeout 10 tailscale status --json 2>/dev/null) || exit 0
peers=$(jq -r '
  .Self as $self | .Peer // {} | .[] |
  select(.Online == true and (.Tags // [] | index("tag:t3-sandbox"))) |
  select(.ID == null or .ID != $self.ID) | .DNSName |
  select(type == "string") | sub("\\.$"; "") | ascii_downcase |
  select(. != ($self.DNSName // "" | sub("\\.$"; "") | ascii_downcase)) |
  select(length <= 253 and test("\\A[a-z0-9]+(?:-+[a-z0-9]+)*(?:\\.[a-z0-9]+(?:-+[a-z0-9]+)*)+\\z")) |
  select(split(".") | all(length <= 63))
' <<<"$status" 2>/dev/null | sort -u) || exit 0
[[ -n $peers ]] || exit 0
if ! links=$(list_links 2>&1); then
  case $links in
    *ServerOwnsDatabaseError* | *'matches the running server'*)
      skip "The T3 CLI and server versions differ. Restart T3 or use its matching CLI." ;;
    *) skip "Couldn't list T3's linked environments. Retrying on the next run." ;;
  esac
fi
jq -e 'type == "array"' <<<"$links" >/dev/null 2>&1 || exit 0

state=${XDG_STATE_HOME:-$HOME/.local/state}/t3-sandbox/link
mkdir -p -- "$state"
ssh_error=$(mktemp)
trap 'rm -f -- "$ssh_error"' EXIT
ssh_peer() {
  local peer=$1 command=$2 status=0
  timeout 30 tailscale ssh "agent@$peer" -F /dev/null -o BatchMode=yes -o ForwardAgent=no \
    -o ForwardX11=no -o ClearAllForwardings=yes -o ConnectTimeout=10 -- "$command" 2>"$ssh_error" || status=$?
  case $status in
    255)
      if grep -Eqi 'Permission denied|connection (refused|timed out)|tailnet policy.*(denies|denied|does not permit)' "$ssh_error" &&
        [[ ! -e $state/$peer ]]; then
        : >"$state/$peer"
        echo "$peer: Tailscale SSH could not connect. Check that the sandbox is reachable and that the tailnet policy includes the SSH rule and port 22 from host/tailnet-policy.md." >&2
      fi ;;
    124) ;; # The remote operation may have used up its deadline.
    *) rm -f -- "$state/$peer" ;;
  esac
  return "$status"
}

mint_command=$(<"$dir/link-mint.sh")
mint_code() {
  local reply
  reply=$(ssh_peer "$1" "$mint_command" </dev/null) || return
  jq -er '.credential | select(type == "string" and test("\\A[A-Za-z0-9_-]+\\z"))' <<<"$reply" 2>/dev/null
}

while IFS= read -r peer; do
  url=https://$peer/
  if reachable "$url" "$links"; then
    prune_links "$url" "$links"
    continue
  fi
  code=$(mint_code "$peer") || continue
  if apply_link "$url" "$code"; then
    prune_after_link "$url"
  fi
done <<<"$peers"

# Send the same fixed functions to the sandbox's Bash. DNS names and credentials
# are data on stdin, so they can never change the command that SSH runs.
peer_functions=$(<"$dir/link-peer.sh")
probe_command=$peer_functions$'\n''mesh_probe'
# shellcheck disable=SC2016 # Expanded by the sandbox's shell.
link_command=$peer_functions$'\n''read -r url code && apply_link "$url" "$code" && prune_after_link "$url"'
while IFS= read -r source_peer; do
  others=$(printf '%s\n' "$peers" | awk -v self="$source_peer" '$0 != self')
  [[ -n $others ]] || continue
  probe_status=0
  candidates=$(ssh_peer "$source_peer" "$probe_command" <<<"$others") || probe_status=$?
  # The probe prints names as it goes. Keep completed results on a deadline.
  ((probe_status == 0 || probe_status == 124)) || continue
  # A sandbox can only request names we sent. Its word about reachability
  # never changes tailnet policy, which also applies when it redeems a code.
  while IFS= read -r peer; do
    if ! grep -Fxq -- "$peer" <<<"$candidates"; then
      continue
    fi
    code=$(mint_code "$peer") || continue
    printf '%s %s\n' "https://$peer/" "$code" | ssh_peer "$source_peer" "$link_command" >/dev/null || true
  done <<<"$others"
done <<<"$peers"
