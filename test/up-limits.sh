#!/usr/bin/env bash
# Exercise up and limits against a fake Incus, with no host devices or sudo.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export T3_TEST_INCUS_STATE=$tmp/state
export XDG_CONFIG_HOME=$tmp/config
mkdir -p "$tmp"/{bin,host,sandbox,fakes} "$T3_TEST_INCUS_STATE/config"
# Substitute a character device that exists even on hosts without KVM.
sed 's|\[\[ ! -c /dev/kvm|[[ ! -c /dev/null|' "$repo/bin/t3-sandbox" >"$tmp/bin/t3-sandbox"
sed 's|! -c /dev/[^ ]*|! -c /dev/null|g' "$repo/host/create.sh" >"$tmp/host/create.sh"
cp "$repo"/host/{acl.yaml,profile.yaml,stay-awake.sh,limits.sh} "$tmp/host/"
# Keep this test headless even on a development machine with a GPU.
# shellcheck disable=SC2016 # expanded in the fake host script
sed 's|/dev/dri/renderD|"$T3_TEST_INCUS_STATE"/renderD|' "$repo/host/render-nodes.sh" >"$tmp/host/render-nodes.sh"
touch "$tmp"/host/{connect,sign-ins}.sh "$tmp/sandbox/pair.sh"
export fake_incus=$repo/test/up-limits-incus.sh fake_bin=$tmp/fakes
cat >"$fake_bin/sudo" <<'EOF'
#!/usr/bin/env bash
: >"$T3_TEST_INCUS_STATE/sudo-called"
exec "$@"
EOF
cat >"$fake_bin/id" <<'EOF'
#!/usr/bin/env bash
echo incus-admin
EOF
cat >"$tmp/host/setup.sh" <<'EOF'
install -m755 "$fake_incus" "$fake_bin/incus"
EOF
chmod +x "$fake_bin"/{sudo,id}
# Leave the real incus and sudo outside the command's PATH, even when the
# test is simulating a machine that hasn't installed Incus yet.
for tool in awk bash cat cut dirname install readlink rm sed uname; do
  ln -s "$(command -v "$tool")" "$fake_bin/$tool"
done
export PATH=$fake_bin:$PATH
export T3_SANDBOX_NAME=test-sandbox T3_SANDBOX_IMAGE=images:test
unset T3_SANDBOX_{AGENTS,MEMORY,CPUS,CPU_PRIORITY,STAY_AWAKE}
command="env PATH=$(printf %q "$fake_bin") bash $(printf %q "$tmp/bin/t3-sandbox") up"
fail() { echo "FAIL $*" >&2; exit 1; }
run() { bash -c "$command"; }
tty_up() { SHELL=$(command -v bash) timeout 10 script -qec "$command" /dev/null; }
get() { incus config get test-sandbox "$1"; }

install -m755 "$fake_incus" "$fake_bin/incus"
if out=$(T3_SANDBOX_MEMORY=4gb run </dev/null 2>&1); then fail "accepted an invalid memory setting"; fi
[[ $out == *T3_SANDBOX_MEMORY* && ! -e $T3_TEST_INCUS_STATE/incus-called && ! -e $T3_TEST_INCUS_STATE/sudo-called ]] ||
  fail "invalid memory didn't stop before setup"

rm "$fake_bin/incus"
out=$(tty_up <<<$'4gb\n512MiB\nall') || fail "interactive up failed: $out"
[[ $(get user.t3-sandbox.memory) == 512MiB && $(get limits.memory) == 512MiB &&
  $(get user.t3-sandbox.cpus) == all ]] ||
  fail "up didn't reject the typo and apply the answers as overrides"
out=$(tty_up </dev/null) || fail "interactive repair failed: $out"
[[ $out != *'Memory limit ['* && $out != *'CPUs ['* &&
  $(get user.t3-sandbox.memory) == 512MiB && $(get limits.memory) == 512MiB ]] ||
  fail "repair asked for limits or dropped the chosen limit"

rm -f "$T3_TEST_INCUS_STATE"/{instance,config/*}
out=$(run <<<$'512MiB\nall') || fail "non-terminal up failed: $out"
[[ -z $(get user.t3-sandbox.memory) && -z $(get user.t3-sandbox.cpus) ]] ||
  fail "non-terminal up saved piped input as answers"
