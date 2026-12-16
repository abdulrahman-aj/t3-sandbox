#!/usr/bin/env bash
# test/ci-apt-get.sh selects healthy mirrors, fails over on index/download 404s
# and stalls, propagates dpkg/postinst failures without retrying, handles
# DEB822 and legacy sources.list, preserves custom mirrors, and refuses to
# overwrite an existing Incus image alias.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
pids=()
cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
  rm -rf "$tmp"
}
trap cleanup EXIT

fail() { echo "FAIL $*" >&2; exit 1; }

# Start a local HTTP server serving $1 on a free port, setting server_port.
# Runs in the parent shell so cleanup's trap kills every server on exit.
start_server() {
  local dir=$1 log=$2
  server_port=
  python3 "$repo/test/mirror-server.py" "$dir" >"$log" 2>&1 &
  pids+=($!)
  for _ in $(seq 50); do
    server_port=$(sed -n 's/^port //p' "$log")
    [[ -n $server_port ]] && return 0
    sleep 0.1
  done
  fail "server for $dir didn't start"
}

mkdir -p "$tmp/bad" \
  "$tmp/partial/ubuntu/dists/resolute/main/binary-amd64" \
  "$tmp/good/ubuntu/dists/resolute/main/binary-amd64" \
  "$tmp/good/ubuntu/dists/resolute-security" \
  "$tmp/custom/ubuntu/dists/resolute/main/binary-amd64"
printf 'Package: xxd\n' >"$tmp/partial/ubuntu/dists/resolute/main/binary-amd64/Packages.xz"
printf 'Package: xxd\n' >"$tmp/good/ubuntu/dists/resolute/main/binary-amd64/Packages.xz"
printf 'Origin: Ubuntu\n' >"$tmp/good/ubuntu/dists/resolute-security/InRelease"
printf 'Package: xxd\n' >"$tmp/custom/ubuntu/dists/resolute/main/binary-amd64/Packages.xz"
printf 'custom\n' >"$tmp/custom/ubuntu/custom-ok"

start_server "$tmp/bad" "$tmp/bad.port"
bad_url="http://127.0.0.1:$server_port/ubuntu"
start_server "$tmp/partial" "$tmp/partial.port"
partial_url="http://127.0.0.1:$server_port/ubuntu"
start_server "$tmp/good" "$tmp/good.port"
good_url="http://127.0.0.1:$server_port/ubuntu"
start_server "$tmp/custom" "$tmp/custom.port"
custom_url="http://127.0.0.1:$server_port/ubuntu"

printf 'VERSION_CODENAME=resolute\n' >"$tmp/os-release"
export T3_SANDBOX_OS_RELEASE="$tmp/os-release"
export T3_SANDBOX_APT_CONF="$tmp/apt.conf.d/99ci-retries"
export T3_SANDBOX_APT_LISTS="$tmp/lists"
mkdir -p "$tmp/lists/partial" "$tmp/bin"

# Stub apt-get that fetches FAKE_APT_PATH (default Packages.xz) from every configured URI.
cat >"$tmp/bin/real-apt" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
path=${FAKE_APT_PATH:-dists/resolute/main/binary-amd64/Packages.xz}
if [[ $T3_SANDBOX_APT_SOURCES == *.sources ]]; then
  uris=$(sed -n 's/^[[:space:]]*URIs:[[:space:]]*//p' "$T3_SANDBOX_APT_SOURCES")
else
  uris=$(awk '/^[[:space:]]*deb(-src)?[[:space:]]/ { for (i = 2; i <= NF; i++) if ($i ~ /^https?:\/\//) { print $i; break } }' "$T3_SANDBOX_APT_SOURCES")
fi
[[ -n $uris ]] || exit 100
for u in $uris; do
  curl -fsS --max-time 2 "${u%/}/$path" >/dev/null || exit 100
done
EOF

# Stub apt-get that stalls for 5s and then fails on --download-only against a broken URI.
cat >"$tmp/bin/real-apt-stall" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ " $* " == *" --download-only "* ]]; then
  uris=$(sed -n 's/^[[:space:]]*URIs:[[:space:]]*//p' "$T3_SANDBOX_APT_SOURCES")
  for u in $uris; do
    if ! curl -fsS --max-time 2 "${u%/}/dists/resolute/main/binary-amd64/Packages.xz" >/dev/null; then
      sleep 5
      exit 100
    fi
  done
fi
EOF

# Stub apt-get where download succeeds on healthy mirrors, but postinst fails on its
# first invocation and would succeed if retried.
cat >"$tmp/bin/real-apt-postinst" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ " $* " == *" --download-only "* ]] || [[ " $* " == *" update "* ]]; then
  uris=$(sed -n 's/^[[:space:]]*URIs:[[:space:]]*//p' "$T3_SANDBOX_APT_SOURCES")
  for u in $uris; do
    curl -fsS --max-time 2 "${u%/}/dists/resolute/main/binary-amd64/Packages.xz" >/dev/null || exit 100
  done
  exit 0
fi
if [[ -n ${FORBID_NO_DOWNLOAD:-} && " $* " == *" --no-download "* ]]; then
  echo "unexpected --no-download for local .deb" >&2
  exit 99
fi
count=0
[[ ! -f $POSTINST_COUNT ]] || count=$(cat "$POSTINST_COUNT")
count=$((count + 1))
echo "$count" >"$POSTINST_COUNT"
((count > 1)) && exit 0
exit 100
EOF
chmod +x "$tmp/bin/real-apt" "$tmp/bin/real-apt-stall" "$tmp/bin/real-apt-postinst"

write_stock_sources() {
  cat >"$1" <<'EOF'
Types: deb
URIs: http://archive.ubuntu.com/ubuntu/
Suites: resolute resolute-updates resolute-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: http://security.ubuntu.com/ubuntu/
Suites: resolute-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
}

# 1. configure selects a healthy mirror over a 404 mirror.
sources=$tmp/ubuntu.sources
write_stock_sources "$sources"
T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" configure 2>/dev/null
T3_SANDBOX_APT_SOURCES="$sources" "$tmp/bin/real-apt" || fail "configure didn't select a healthy mirror"

# 2. update fails over when the active mirror passes Packages.xz but 404s the security index.
sed -i "s|^URIs:.*|URIs: $partial_url|" "$sources"
T3_SANDBOX_REAL_APT="$tmp/bin/real-apt" \
  FAKE_APT_PATH=dists/resolute-security/InRelease \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$partial_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" update -q 2>/dev/null ||
  fail "update didn't fail over when security index returned 404"

# 3. install fails over from a 404 mirror, handles options before `install`, and clears stale lists.
sed -i "s|^URIs:.*|URIs: $bad_url|" "$sources"
touch "$tmp/lists/stale_Packages" "$tmp/lists/lock" "$tmp/lists/partial/half"
T3_SANDBOX_REAL_APT="$tmp/bin/real-apt" \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" -o DPkg::Lock::Timeout=600 install -yq --no-install-recommends xxd vim 2>/dev/null ||
  fail "install didn't fail over from a 404 mirror"
[[ ! -e $tmp/lists/stale_Packages && ! -e $tmp/lists/partial/half ]] || fail "stale apt lists weren't cleared"
[[ -e $tmp/lists/lock ]] || fail "apt lists lock file was deleted"

# 4. install fails over promptly when --download-only stalls past the download timeout.
sed -i "s|^URIs:.*|URIs: $bad_url|" "$sources"
start=$SECONDS
T3_SANDBOX_REAL_APT="$tmp/bin/real-apt-stall" \
  T3_SANDBOX_APT_DOWNLOAD_TIMEOUT=1 \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" install -yq xxd vim 2>/dev/null ||
  fail "install didn't fail over from a stalled download"
elapsed=$((SECONDS - start))
((elapsed < 4)) || fail "stalled download recovery took ${elapsed}s (timeout didn't trigger)"

# 5. dpkg/postinst failure after a clean download is propagated without retrying (repo and local .deb).
sed -i "s|^URIs:.*|URIs: $good_url|" "$sources"
rm -f "$tmp/postinst-repo"
if POSTINST_COUNT="$tmp/postinst-repo" \
  T3_SANDBOX_REAL_APT="$tmp/bin/real-apt-postinst" \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$good_url,$partial_url" \
  bash "$repo/test/ci-apt-get.sh" install -yq xxd 2>/dev/null; then
  fail "wrapper masked a dpkg/postinst failure by retrying"
fi
[[ $(cat "$tmp/postinst-repo") == 1 ]] || fail "dpkg/postinst ran more than once"

sed -i "s|^URIs:.*|URIs: $bad_url|" "$sources"
rm -f "$tmp/postinst-deb"
if POSTINST_COUNT="$tmp/postinst-deb" \
  FORBID_NO_DOWNLOAD=1 \
  T3_SANDBOX_REAL_APT="$tmp/bin/real-apt-postinst" \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" install -yq /tmp/t3-sandbox.deb 2>/dev/null; then
  fail "wrapper masked a local .deb postinst failure"
fi
[[ $(cat "$tmp/postinst-deb") == 1 ]] || fail "local .deb postinst ran more than once"

# 6. Legacy one-line /etc/apt/sources.list format works end-to-end.
legacy=$tmp/sources.list
cat >"$legacy" <<'EOF'
# comment line
deb http://archive.ubuntu.com/ubuntu resolute main restricted universe multiverse
deb http://archive.ubuntu.com/ubuntu resolute-updates main restricted universe multiverse
deb http://security.ubuntu.com/ubuntu resolute-security main restricted universe multiverse
EOF
T3_SANDBOX_REAL_APT="$tmp/bin/real-apt" \
  T3_SANDBOX_APT_SOURCES="$legacy" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" update -q 2>/dev/null ||
  fail "update failed on legacy sources.list"

# 7. Custom non-Ubuntu mirrors are untouched by configure.
cat >"$sources" <<EOF
Types: deb
URIs: $custom_url
Suites: resolute resolute-security
Components: main
EOF
T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" configure 2>/dev/null
T3_SANDBOX_APT_SOURCES="$sources" FAKE_APT_PATH=custom-ok "$tmp/bin/real-apt" ||
  fail "configure overwrote a custom mirror"

# 8. Non-update/install subcommands pass straight through.
T3_SANDBOX_REAL_APT="$tmp/bin/real-apt" \
  T3_SANDBOX_APT_SOURCES="$sources" \
  bash "$repo/test/ci-apt-get.sh" clean || fail "clean didn't pass through"

# 9. prepare-image refuses to overwrite or delete an existing Incus image alias.
cat >"$tmp/bin/incus" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == image && $2 == info && $3 == existing-alias ]]; then exit 0; fi
if [[ $1 == image && $2 == delete ]]; then touch "$INCUS_DELETED"; exit 0; fi
exit 1
EOF
chmod +x "$tmp/bin/incus"
if PATH="$tmp/bin:$PATH" INCUS_DELETED="$tmp/deleted" \
  bash "$repo/test/ci-apt-get.sh" prepare-image existing-alias 2>/dev/null; then
  fail "prepare-image overwrote an existing image alias"
fi
[[ ! -e $tmp/deleted ]] || fail "prepare-image deleted an existing image alias"

echo apt-mirror-ok
