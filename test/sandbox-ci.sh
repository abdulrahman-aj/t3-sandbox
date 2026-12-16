#!/usr/bin/env bash
# Test everything inside the Ubuntu sandbox directly on a host with Incus (no
# nested VM). Runs in CI alongside host-only VM checks so sandbox-internal
# suites (toolbox, desktop, agent subset, sign-ins, update checks) run once
# instead of once per host distro.
# Usage: sudo bash test/sandbox-ci.sh
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
name="t3s-sandbox-ci"
ci_image="t3s-ci-ubuntu-$$"
ci_image_created=
pkg_root=
shopt -s nullglob
debs=("$repo"/out/packages/*.deb)
shopt -u nullglob
if ((${#debs[@]} > 0)); then
  pkg_root=$(mktemp -d)
  dpkg-deb -x "${debs[0]}" "$pkg_root"
  t3s="$pkg_root/usr/bin/t3-sandbox"
  share="$pkg_root/usr/share/t3-sandbox"
elif [[ -n ${CI:-} ]]; then
  echo "missing built .deb in $repo/out/packages" >&2
  exit 1
else
  t3s="$repo/bin/t3-sandbox"
  share="$repo"
fi
export T3_SANDBOX_NAME=$name

cleanup() {
  incus delete --force "$name" >/dev/null 2>&1 || true
  [[ -z $ci_image_created ]] || incus image delete "$ci_image" >/dev/null 2>&1 || true
  [[ -z $pkg_root ]] || rm -rf "$pkg_root"
  rm -rf /opt/fake-opencode /tmp/cache-a /tmp/cache-b /tmp/cache-c /tmp/cache-doctor
}
trap cleanup EXIT

# create.sh needs /dev/vsock and /dev/vhost-vsock; Incus loads vhost_vsock on
# VM launch, so load it explicitly when running containers without a VM.
if [[ ! -c /dev/vhost-vsock ]]; then
  modprobe vhost_vsock || true
fi

fail() { echo "FAIL $*" >&2; exit 1; }
as_agent() { incus exec "$name" -- su - agent -c "$1"; }

echo "== create sandbox"
bash "$repo/test/ci-apt-get.sh" prepare-image "$ci_image"
ci_image_created=1
bash "$share/host/create.sh" "$name" "$ci_image"
incus image delete "$ci_image"
ci_image_created=
# An agent's shell has a pipe on stdin that never closes; snapshot must not wait on it.
# shellcheck disable=SC2217 # keep sleep's stdin closed while holding stdout open
timeout 60 "$t3s" snapshot probe < <(sleep 600 </dev/null 2>/dev/null)

echo "== checks"
# Nested `docker run` is checked on every supported host distro VM in
# test/host-setup.sh (the ubuntu-24.04 runner's Incus 6.0.0 AppArmor blocks
# nested sysctl writes inside Docker containers).
# shellcheck disable=SC2016 # expanded by the sandbox's shell
as_agent 'for c in claude codex opencode agy t3 nix docker gh; do command -v $c >/dev/null || { echo "missing $c"; exit 1; }; done; echo tools-ok'

# The agent toolbox and its config, and the agent's PATH from every way in.
bash "$repo/test/sandbox.sh" "$name"

# T3 runs without any Tailscale login, on loopback only.
incus exec "$name" -- curl -fsS -o /dev/null --retry 90 --retry-delay 2 --retry-all-errors \
  --retry-max-time 180 http://127.0.0.1:3773/ ||
  { as_agent 't3 service status; find ~/.t3 -name boot-service.log -exec tail -n 40 {} +'; exit 1; }
ips=$(incus exec "$name" -- hostname -I)
[[ $ips == *[0-9a-f]* ]] || fail "the sandbox has no address but loopback"
for ip in $ips; do
  [[ $ip != *:* ]] || ip="[$ip]"
  if incus exec "$name" -- curl -s -o /dev/null --max-time 5 "http://$ip:3773/"; then
    fail "T3 answers on $ip"
  fi
done

echo "== sign-ins and pair"
all_agents=claude,codex,agy,opencode
install -D -m 0755 "$repo/test/fake-opencode.sh" /opt/fake-opencode/opencode
timeout 120 sudo bash "$share/host/sign-ins.sh" "$name" "$all_agents" up "/opt/fake-opencode:$PATH" </dev/null
as_agent 'opencode auth list | grep -q "OpenCode Go"'
[[ $(timeout 120 bash "$share/host/sign-ins.sh" "$name" "$all_agents" doctor </dev/null | wc -l) == 4 ]]
as_agent "opencode auth logout 'OpenCode Go' cred_0testsandboxfakekey0000000 </dev/null >/dev/null &&
  mkdir -p ~/.t3/caches && echo '{\"auth\":{\"status\":\"authenticated\"}}' >~/.t3/caches/opencode.json"
report=$(bash "$share/host/sign-ins.sh" "$name" opencode doctor </dev/null)
[[ -n $report && $report != ok* ]] || fail "doctor reported OpenCode Go as: $report"

incus file push "$repo/test/fake-tailscale.sh" "$name/tmp/fake-tailscale.sh"
incus exec "$name" -- install -o agent -g agent -m 0755 /tmp/fake-tailscale.sh /home/agent/.local/bin/tailscale
incus exec "$name" -- rm /usr/local/share/t3-sandbox/pair.sh
link=$("$t3s" pair </dev/null)
incus exec "$name" -- rm /home/agent/.local/bin/tailscale
[[ $link =~ ^https://test-sandbox\.example\.ts\.net/pair#token=[^[:space:]]+$ ]] ||
  fail "expected one pairing link, got: $link"

incus config set "$name" user.t3-sandbox.version=0.0.1
if out=$(T3_SANDBOX_AGENTS=$'claude\nnope' timeout 60 "$t3s" up 2>&1 </dev/null); then
  fail "up accepted T3_SANDBOX_AGENTS with a bad name on its second line"
fi
[[ $out == *T3_SANDBOX_AGENTS* ]] || fail "up failed for another reason: $out"
[[ $(incus config get "$name" user.t3-sandbox.version) == 0.0.1 ]] ||
  fail "a failed up recorded its version as applied"

echo "== worker choice"
[[ $("$t3s" worker </dev/null) == no ]] || fail "an instance without a worker setting opted in"
"$t3s" worker yes </dev/null
[[ $(T3_SANDBOX_WORKER=no "$t3s" worker </dev/null) == yes ]] || fail "worker didn't persist the Incus override"
"$t3s" worker reset </dev/null
[[ $("$t3s" worker </dev/null) == no ]] || fail "worker reset didn't restore the default"

echo "== update checks"
unreachable=(HTTPS_PROXY=http://127.0.0.1:1 https_proxy=http://127.0.0.1:1)
status() { env XDG_CACHE_HOME="/tmp/cache-$1" "${@:3}" bash "$share/host/status.sh" "$name" "$2"; }
update() { status "$@" | sed -n 's/^update=//p'; }
doctor_infos() { env XDG_CACHE_HOME=/tmp/cache-doctor "${@:2}" bash "$share/host/status.sh" "$name" "$1" doctor | grep -c '^info '; }
expect() { [[ $2 == "$3" ]] || fail "$1: got '$2', expected '$3'"; }
incus config set "$name" user.t3-sandbox.version=999.9.0
expect "installed but not applied" "$(update a 999.10.0)" up
expect "installed and applied" "$(update a 999.9.0)" ''
expect "an older version installed, as after a rollback" "$(update a 999.8.0)" up
expect "doctor, installed but not applied" "$(doctor_infos 999.10.0)" 1
expect "doctor, nothing to do" "$(doctor_infos 999.9.0)" 0
incus config set "$name" user.t3-sandbox.version=0.0.1
expect "a newer release" "$(update b 0.0.1)" release
[[ -n $(status b 0.0.1 | sed -n 's/^latest=//p') ]] || fail "no latest release"
expect "a newer release, cached" "$(update b 0.0.1 "${unreachable[@]}")" release
expect "an unreachable GitHub" "$(update c 0.0.1 "${unreachable[@]}")" ''
incus config set "$name" user.t3-sandbox.version=0.0.0
expect "doctor, a newer release and one not applied" "$(doctor_infos 0.0.1)" 2
expect "doctor, an unreachable GitHub" "$(doctor_infos 0.0.1 "${unreachable[@]}")" 1
out=$(bash "$share/host/doctor.sh" no-sandbox claude 0.0.1 2>&1) && fail "doctor passed with no sandbox"
[[ $out == info* && $out == *FAIL* ]] || fail "doctor with no sandbox printed: $out"

echo "== outdated opencode and agent subset"
# shellcheck disable=SC2016 # expanded in the sandbox
if ! as_agent 'mise uninstall --all opencode && mise use -g opencode@1.19.6 &&
  sed -i "s/^opencode = .*/opencode = \"latest\"/" ~/.config/mise/config.toml' >/dev/null 2>&1 ||
  as_agent 'bash /usr/local/share/t3-sandbox/agents-told.sh opencode' >/dev/null; then
  fail "couldn't set up an OpenCode that doctor's check fails on"
fi
bash "$share/host/create.sh" "$name" images:ubuntu/26.04 '' '' '' claude,opencode
as_agent 'bash /usr/local/share/t3-sandbox/agents-told.sh opencode' || fail "up didn't update an outdated OpenCode"
as_agent 'claude --version && opencode --version && ! codex --version && ! agy --version' >/dev/null 2>&1
[[ $(bash "$share/host/sign-ins.sh" "$name" claude,opencode doctor </dev/null | wc -l) == 2 ]]

echo "== apt 404 failover"
# Exercise real Ubuntu apt-get failing over when the active mirror returns 404.
# Fail if tree is already installed so this always forces a real download.
# shellcheck disable=SC2016 # expanded in the sandbox
incus exec "$name" -- bash -euo pipefail -c '
  if command -v tree >/dev/null; then
    echo "FAIL tree is already installed; cannot force a real download" >&2
    exit 1
  fi
  apt-get clean
  empty=$(mktemp -d)
  python3 -m http.server 18080 --bind 127.0.0.1 --directory "$empty" >/dev/null 2>&1 &
  srv=$!
  trap "kill $srv 2>/dev/null || true; rm -rf \"$empty\"" EXIT
  for _ in $(seq 20); do bash -c ": <>/dev/tcp/127.0.0.1/18080" 2>/dev/null && break; sleep 0.1; done
  set_bad() {
    if [[ -s /etc/apt/sources.list.d/ubuntu.sources ]]; then
      sed -i "s|^[[:space:]]*URIs:.*|URIs: http://127.0.0.1:18080/ubuntu|" /etc/apt/sources.list.d/ubuntu.sources
    else
      awk "{ for (i = 2; i <= NF; i++) if (\$i ~ /^https?:\/\//) { \$i = \"http://127.0.0.1:18080/ubuntu\"; break } } { print }" /etc/apt/sources.list >/etc/apt/sources.list.new
      mv /etc/apt/sources.list.new /etc/apt/sources.list
    fi
  }
  mirrors="http://127.0.0.1:18080/ubuntu,http://us-west-2.ec2.archive.ubuntu.com/ubuntu,http://azure.archive.ubuntu.com/ubuntu,http://archive.ubuntu.com/ubuntu"
  set_bad
  T3_SANDBOX_APT_MIRRORS="$mirrors" apt-get update -q
  set_bad
  T3_SANDBOX_APT_MIRRORS="$mirrors" apt-get install -yq --no-install-recommends tree
  command -v tree >/dev/null && tree --version >/dev/null
'

echo "== desktop"
"$t3s" desktop </dev/null
incus file push "$repo/test/desktop-agent.sh" "$name/tmp/desktop-agent.sh"
as_agent 'bash /tmp/desktop-agent.sh'
"$t3s" desktop stop </dev/null
incus exec "$name" -- sh -c '! pgrep -u agent -f "Xvnc|websockify|xfce4-session|xfconfd"'

echo "PASS sandbox-ci"
