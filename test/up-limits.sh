#!/usr/bin/env bash
# Exercise up and limits against a fake Incus, with no host devices or sudo.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export T3_TEST_INCUS_STATE=$tmp/state
export XDG_CONFIG_HOME=$tmp/config
mkdir -p "$tmp"/{bin,host,sandbox,fakes} "$XDG_CONFIG_HOME/t3-sandbox" "$T3_TEST_INCUS_STATE/config"
# Substitute a character device that exists even on hosts without KVM.
sed 's|\[\[ ! -c /dev/kvm|[[ ! -c /dev/null|' "$repo/bin/t3-sandbox" >"$tmp/bin/t3-sandbox"
sed 's|! -c /dev/[^ ]*|! -c /dev/null|g' "$repo/host/create.sh" >"$tmp/host/create.sh"
cp "$repo"/host/{acl.yaml,profile.yaml,stay-awake.sh,limits.sh,worker.sh,connect.sh,tailnet-policy.{md,sh}} "$tmp/host/"
# Keep this test headless even on a development machine with a GPU.
# shellcheck disable=SC2016 # expanded in the fake host script
sed 's|/dev/dri/renderD|"$T3_TEST_INCUS_STATE"/renderD|' "$repo/host/render-nodes.sh" >"$tmp/host/render-nodes.sh"
touch "$tmp"/host/{t3-ready,sign-ins}.sh "$tmp/sandbox/pair.sh"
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
cat >"$fake_bin/hostnamectl" <<'EOF'
#!/usr/bin/env bash
[[ -n ${test_chassis:-} ]] && echo "$test_chassis"
EOF
cat >"$fake_bin/gh" <<'EOF'
#!/usr/bin/env bash
echo fake-token
EOF
chmod +x "$fake_bin"/{sudo,id,hostnamectl,gh}
# Leave the real incus and sudo outside the command's PATH, even when the
# test is simulating a machine that hasn't installed Incus yet.
real_cat=$(command -v cat)
export real_cat
cat >"$fake_bin/cat" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == /sys/class/dmi/id/chassis_type ]]; then
  [[ -n ${test_dmi:-} ]] && echo "$test_dmi"
else
  exec "$real_cat" "$@"
fi
EOF
chmod +x "$fake_bin/cat"
for tool in awk bash cut dirname install readlink rm sed uname git jq sh mktemp tee grep; do
  ln -s "$(command -v "$tool")" "$fake_bin/$tool"
done
export PATH=$fake_bin:$PATH
export T3_SANDBOX_NAME=test-sandbox T3_SANDBOX_IMAGE=images:test
unset T3_SANDBOX_{AGENTS,MEMORY,CPUS,CPU_PRIORITY,STAY_AWAKE,WORKER}
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=Tester
export GIT_CONFIG_KEY_1=user.email GIT_CONFIG_VALUE_1=test@example.com
export test_chassis=laptop
base=tag:t3-sandbox worker=tag:t3-sandbox-worker
set_tags() { printf '%s' "$1" >"$T3_TEST_INCUS_STATE/tags"; }
set_tags "$base"
command="env PATH=$(printf %q "$fake_bin") bash $(printf %q "$tmp/bin/t3-sandbox") up"
fail() { echo "FAIL $*" >&2; exit 1; }
run() { bash -c "$command ${1-}"; }
tty_up() { SHELL=$(command -v bash) timeout 10 script -qec "$command ${1-}" /dev/null; }
get() { incus config get test-sandbox "$1"; }

install -m755 "$fake_incus" "$fake_bin/incus"
if out=$(T3_SANDBOX_MEMORY=4gb run </dev/null 2>&1); then fail "accepted an invalid memory setting"; fi
[[ $out == *T3_SANDBOX_MEMORY* && ! -e $T3_TEST_INCUS_STATE/incus-called && ! -e $T3_TEST_INCUS_STATE/sudo-called ]] ||
  fail "invalid memory didn't stop before setup"

rm "$fake_bin/incus"
out=$(tty_up <<<$'4gb\n512MiB\nall\n') || fail "interactive up failed: $out"
[[ $(get user.t3-sandbox.memory) == 512MiB && $(get limits.memory) == 512MiB &&
  $(get user.t3-sandbox.cpus) == all ]] ||
  fail "up didn't reject the typo and apply the answers as overrides"
[[ $(get user.t3-sandbox.worker) == no ]] || fail "a laptop defaulted to accepting heavy jobs"
out=$(tty_up </dev/null) || fail "interactive repair failed: $out"
[[ $out != *'Memory limit ['* && $out != *'CPUs ['* &&
  $(get user.t3-sandbox.memory) == 512MiB && $(get limits.memory) == 512MiB ]] ||
  fail "repair asked for limits or dropped the chosen limit"

fresh() { rm -f "$T3_TEST_INCUS_STATE"/{instance,config/*}; }
worker_cmd() { bash "$tmp/bin/t3-sandbox" worker "$@"; }
requested() { cat "$T3_TEST_INCUS_STATE/requested-tags"; }
# Compare tag membership irrespective of serialization order.
requested_set() {
  jq -en --arg actual "$(requested)" --arg expected "$1" \
    '($actual | split(",") | sort) == ($expected | split(",") | sort)' >/dev/null
}

export test_chassis=desktop
fresh
out=$(run <<<$'512MiB\nall') || fail "non-terminal up failed: $out"
[[ -z $(get user.t3-sandbox.memory) && -z $(get user.t3-sandbox.cpus) ]] ||
  fail "non-terminal up saved piped input as answers"

[[ $(worker_cmd) == no ]] || fail "non-terminal up opted in on desktop"
requested_set "$base" || fail "non-terminal up advertised the worker tag"

fresh
out=$(tty_up --no-prompt <<<$'\n\n\nyes') || fail "TTY up --no-prompt failed: $out"
[[ $(worker_cmd) == no ]] || fail "--no-prompt opted in on desktop"
requested_set "$base" || fail "--no-prompt advertised the worker tag"

fresh
set_tags "$base"
out=$(test_chassis='' test_dmi=31 tty_up <<<$'\n\n') || fail "up with only DMI chassis info failed: $out"
[[ $(get user.t3-sandbox.worker) == no ]] || fail "portable DMI chassis didn't default to no"

fresh
set_tags "$worker,$base"
out=$(tty_up <<<$'\n\n') || fail "desktop interactive up failed: $out"
[[ $(get user.t3-sandbox.worker) == yes ]] || fail "desktop default wasn't saved"
requested_set "$base,$worker" || fail "desktop default wasn't advertised"

fresh
out=$(test_chassis=laptop tty_up <<<$'\n\nmaybe\nYeS') || fail "worker prompt didn't retry: $out"
[[ $(get user.t3-sandbox.worker) == yes ]] || fail "worker answer wasn't saved"

printf '%s\n' T3_SANDBOX_WORKER=no >"$XDG_CONFIG_HOME/t3-sandbox/config"
out=$(run </dev/null) || fail "worker override didn't beat config: $out"
requested_set "$base,$worker" || fail "worker override didn't affect advertised tags"

reauthed() { [[ -e $T3_TEST_INCUS_STATE/reauthed ]] && rm "$T3_TEST_INCUS_STATE/reauthed"; }
# The tags the device ends up with, compared as a set.
assigned_set() {
  jq -en --arg actual "$(cat "$T3_TEST_INCUS_STATE/tags")" --arg expected "$1" \
    '($actual | split(",") | sort) == ($expected | split(",") | sort)' >/dev/null
}
rm -f "$T3_TEST_INCUS_STATE/reauthed"
# The same tags in another order still match.
set_tags "$worker,$base"
out=$(run </dev/null) || fail "up with matching tags failed: $out"
! reauthed || fail "up asked for a login although the tags already matched"

# A restarting daemon's missing tags aren't a change.
# A fake clock: each wait counts, so setup time can't end the restart early.
cat >"$fake_bin/sleep" <<'SLEEP'
#!/usr/bin/env bash
printf %s $(($(<"$T3_TEST_INCUS_STATE/slept") + 1)) >"$T3_TEST_INCUS_STATE/slept"
SLEEP
chmod +x "$fake_bin/sleep"
restart() { printf 0 >"$T3_TEST_INCUS_STATE/slept"; printf %s "$1" >"$T3_TEST_INCUS_STATE/restart-waits"; }
restart 2
out=$(run </dev/null) || fail "up after a daemon restart failed: $out"
! reauthed || fail "up asked for a login while the daemon was restarting"
restart 1000
if out=$(run </dev/null 2>&1); then fail "up went on although the daemon never reconnected"; fi
! reauthed || fail "up asked for a login when the daemon never reconnected"
rm "$T3_TEST_INCUS_STATE/restart-waits"
# A keyed device can wait in Starting inside the network map; its tags decide.
printf Starting >"$T3_TEST_INCUS_STATE/backend-state"
printf 0 >"$T3_TEST_INCUS_STATE/slept"
out=$(run </dev/null) || fail "up with a starting device failed: $out"
! reauthed || fail "up asked for a login for a starting device with matching tags"
[[ $(<"$T3_TEST_INCUS_STATE/slept") == 0 ]] || fail "up waited although the tags were known"
rm "$T3_TEST_INCUS_STATE/backend-state"

# Retagging a logged-in device needs a login, or Tailscale expires its key.
worker_cmd reset >/dev/null
out=$(run </dev/null) || fail "up didn't drop the worker tag: $out"
reauthed || fail "dropping the worker tag didn't log in"
assigned_set "$base" || fail "dropping the worker tag left the wrong tags"

out=$(T3_SANDBOX_WORKER=yes run </dev/null) || fail "up didn't add the worker tag: $out"
reauthed || fail "adding the worker tag didn't log in"
assigned_set "$base,$worker" || fail "adding the worker tag left the wrong tags"

# The same holds while Tailscale is stopped.
printf Stopped >"$T3_TEST_INCUS_STATE/backend-state"
out=$(run </dev/null) || fail "up didn't retag a stopped device: $out"
reauthed || fail "retagging a stopped device didn't log in"
assigned_set "$base" || fail "retagging a stopped device left the wrong tags"

# A device whose key expired after an earlier retag waits for a login.
printf NeedsLogin >"$T3_TEST_INCUS_STATE/backend-state"
out=$(run </dev/null) || fail "up didn't recover a device waiting for a login: $out"
reauthed || fail "up didn't log in a device waiting for a login"

# If the login still leaves the wrong tags, up names the fix.
printf %s "$worker,$base" >"$T3_TEST_INCUS_STATE/login-tags"
set_tags "$worker,$base"
if out=$(run </dev/null 2>&1); then fail "up accepted tags that didn't match"; fi
[[ $out == *'Tailscale admin console'* ]] || fail "a tag mismatch lacked a fix"
rm "$T3_TEST_INCUS_STATE/login-tags"
set_tags "$worker,$base"
worker_cmd no >/dev/null
[[ $(T3_SANDBOX_WORKER=yes worker_cmd) == no ]] || fail "worker command didn't save an override"
echo up-limits-and-worker-ok
