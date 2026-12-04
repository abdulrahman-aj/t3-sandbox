#!/usr/bin/env bash
# Run the link timer's job with a fake tailnet and a separate T3 for each node.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
TEST_REAL_TIMEOUT=$(command -v timeout)
export TEST_REAL_TIMEOUT
TEST_LINK=$(mktemp -d)
export TEST_LINK
trap 'rm -rf -- "$TEST_LINK"' EXIT
export HOME=$TEST_LINK/leaf XDG_STATE_HOME=$TEST_LINK/state
export PATH=$TEST_LINK/bin:$PATH
mkdir -p "$HOME/.t3/userdata" "$TEST_LINK/sandbox/.local/bin" "$TEST_LINK/bin"
for tool in tailscale ssh t3 curl timeout; do
  ln -s "$repo/test/link-fake.py" "$TEST_LINK/bin/$tool"
done
ln -s "$TEST_LINK/bin/t3" "$TEST_LINK/sandbox/.local/bin/t3"
jq -n --argjson pid "$$" '{pid: $pid, origin: "http://127.0.0.1:3773"}' >"$HOME/.t3/userdata/server-runtime.json"

fail() { echo "FAIL $*" >&2; exit 1; }
run() { bash "$repo/host/link.sh"; }
state=$TEST_LINK/tailnet.json
settings=$HOME/.t3/userdata/settings.json
update() {
  jq "$@" "$state" >"$state.next"
  mv "$state.next" "$state"
}
expect() {
  jq -e "$1" "$state" >/dev/null || fail "$2"
}

cat >"$state" <<'JSON'
{
  "status": {
    "Self": {"ID": "self", "DNSName": "leaf.example.ts.net."},
    "Peer": {
      "a": {"DNSName":"fresh.example.ts.net.", "Online":true, "Tags":["tag:t3-sandbox"]},
      "b": {"DNSName":"linked.example.ts.net.", "Online":true, "Tags":["tag:t3-sandbox"]},
      "c": {"DNSName":"rebuilt.example.ts.net.", "Online":true, "Tags":["tag:t3-sandbox"]},
      "d": {"DNSName":"offline.example.ts.net.", "Online":false, "Tags":["tag:t3-sandbox"]},
      "e": {"DNSName":"other.example.ts.net.", "Online":true, "Tags":["tag:other"]},
      "f": {"DNSName":"bad.example.ts.net\nfake.example.ts.net.", "Online":true, "Tags":["tag:t3-sandbox"]},
      "g": {"DNSName":"wrong.example.ts.net/path", "Online":true, "Tags":["tag:t3-sandbox"]},
      "h": {"ID":"self", "DNSName":"leaf.example.ts.net.", "Online":true, "Tags":["tag:t3-sandbox"]},
      "i": {"DNSName":"bad-code.example.ts.net.", "Online":true, "Tags":["tag:t3-sandbox"]},
      "j": {"DNSName":"failed.example.ts.net.", "Online":true, "Tags":["tag:t3-sandbox"]}
    }
  },
  "credentials": {"bad-code.example.ts.net": "fake_pairing_code\n"},
  "failed_links": ["https://failed.example.ts.net/"],
  "links": {
    "leaf": [
      {"environmentId":"linked","urls":["https://linked.example.ts.net"],"status":"reachable"},
      {"environmentId":"fresh.example.ts.net","urls":["https://fresh.example.ts.net/"],"status":"expired"},
      {"environmentId":"old","urls":["https://rebuilt.example.ts.net"],"status":"unreachable"},
      {"environmentId":"offline","urls":["https://offline.example.ts.net/"],"status":"expired"},
      {"environmentId":"failed","urls":["https://failed.example.ts.net/"],"status":"unreachable"}
    ]
  }
}
JSON

echo '{"linkedEnvironmentsEnabled":false}' >"$settings"
run >/dev/null
expect 'has("minted") | not' "minted with Linked environments off"
echo '{"linkedEnvironmentsEnabled":true}' >"$settings"
update '.mismatch = true'
run >/dev/null
expect 'has("minted") | not' "minted with a CLI/server version mismatch"
update '.mismatch = false'
run

expect '(.minted | sort) == ["bad-code.example.ts.net","failed.example.ts.net","fresh.example.ts.net","rebuilt.example.ts.net"]' \
  "minted for a peer that was already linked or not eligible"
expect '.links.leaf | any(.environmentId == "fresh.example.ts.net" and .status == "reachable")' \
  "expired row was not renewed"
expect '.links.leaf | any(.environmentId == "rebuilt.example.ts.net" and .status == "reachable") and
        all(.environmentId != "old") and any(.environmentId == "offline") and any(.environmentId == "failed")' \
  "replacement was not linked, or cleanup removed the wrong rows"
expect '.links.leaf | all(.environmentId != "bad-code.example.ts.net")' "accepted a credential containing a newline"

# A completed link can be temporarily unreachable. Keep the old row
# until a later run sees the replacement answering.
update '
  .status.Peer |= {j} |
  .failed_links = [] |
  .new_link_status = {"https://failed.example.ts.net/":"unreachable"}
'
run
expect '.links.leaf | any(.environmentId == "failed") and
        any(.environmentId == "failed.example.ts.net" and .status == "unreachable")' \
  "pruned an old row when the replacement did not answer"
update '(.links.leaf[] | select(.environmentId == "failed.example.ts.net")).status = "reachable"'
run
expect '.links.leaf | all(.environmentId != "failed") and any(.environmentId == "offline")' \
  "did not retry leaf cleanup when the replacement was already reachable"

# Let A reach B, but also make it ask for itself and a name outside discovery.
# The leaf's T3 already has both peers, so only a mesh operation can mint now.
update '
  .status.Peer = {
    a: {DNSName:"fresh.example.ts.net.", Online:true, Tags:["tag:t3-sandbox"]},
    b: {DNSName:"linked.example.ts.net.", Online:true, Tags:["tag:t3-sandbox"]}
  } |
  .minted = [] |
  .mesh = {"fresh.example.ts.net":["linked.example.ts.net"]} |
  .probe_timeouts = ["fresh.example.ts.net"] |
  .forged = {"fresh.example.ts.net":["fresh.example.ts.net","other.example.ts.net"]}
'
run
expect '.minted == ["linked.example.ts.net"] and
        (.links["fresh.example.ts.net"] | any(.environmentId == "linked.example.ts.net"))' \
  "mesh lost a result at the deadline or minted for a name that the leaf did not send"
update '
  .minted = [] |
  .probe_timeouts = [] |
  .links["fresh.example.ts.net"] += [
    {environmentId:"old-mesh", urls:["https://linked.example.ts.net"], status:"unreachable"},
    {environmentId:"offline-mesh", urls:["https://offline.example.ts.net"], status:"expired"}
  ]
'
run
expect '.minted == [] and
        (.links["fresh.example.ts.net"] | all(.environmentId != "old-mesh") and
          any(.environmentId == "offline-mesh") and any(.environmentId == "linked.example.ts.net"))' \
  "did not retry mesh cleanup, removed an offline peer, or minted for an existing link"

# Refuse before minting even if the candidate can reach port 443.
for serve in \
  '{"Web":{"linked.example.ts.net:443":{"Handlers":{"/":{},"/desktop":{}}}}}' \
  '{"AllowFunnel":{"linked.example.ts.net:8443":true}}' \
  '{"Foreground":{"session":{"AllowFunnel":{"linked.example.ts.net:443":true}}}}' \
  '{"TCP":{"443":{"TCPForward":"127.0.0.1:5900"}}}' \
  '{"Services":{"svc:desktop":{"TCP":{"443":{"HTTPS":true}}}}}'; do
  # shellcheck disable=SC2016 # A jq variable.
  update --argjson serve "$serve" '
    .serve = {"linked.example.ts.net":$serve} | .links["fresh.example.ts.net"] = []
  '
  run
  expect '.minted == [] and .links["fresh.example.ts.net"] == []' "minted while Serve or Funnel exposed an unsafe path"
done

# A still knows B by its tailnet address, but the mesh cannot reach B.
# Discovery alone must not make this row eligible for cleanup.
update '
  del(.mesh, .serve) |
  .links["fresh.example.ts.net"] = [
    {environmentId:"unreachable-mesh", urls:["https://linked.example.ts.net/"], status:"unreachable"}
  ]
'
run
expect '.links["fresh.example.ts.net"] | any(.environmentId == "unreachable-mesh")' \
  "mesh pruned an unreachable row without a reachable replacement"

# Each transport failure is reported on entry. Let a successful SSH call
# clear the state before simulating the next failure.
for error in 'Connection timed out during banner exchange' \
  'tailnet policy does not permit you to SSH to this node'; do
  # shellcheck disable=SC2016 # A jq variable.
  update --arg error "$error" '.ssh_errors = {"fresh.example.ts.net":$error}'
  out=$(run 2>&1)
  [[ -n $out && $out != *$'\n'* ]] || fail "expected one SSH notice for $error"
  [[ -z $(run 2>&1) ]] || fail "an unchanged SSH failure was logged again"
  update 'del(.ssh_errors)'
  [[ -z $(run 2>&1) ]] || fail "logged an SSH failure after recovery"
done
