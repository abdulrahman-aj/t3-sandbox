#!/usr/bin/env bash
# test/ci-apt-get.sh picks a healthy mirror over a 404 mirror, fails over and
# clears stale lists when apt-get fails or stalls on the active mirror, handles
# both DEB822 and legacy sources.list, passes other subcommands through, and
# leaves custom non-Ubuntu mirrors untouched.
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
  "$tmp/good/ubuntu/dists/resolute/main/binary-amd64" \
  "$tmp/custom/ubuntu/dists/resolute/main/binary-amd64"
printf 'Package: xxd\n' >"$tmp/good/ubuntu/dists/resolute/main/binary-amd64/Packages.xz"
printf 'Package: xxd\n' >"$tmp/custom/ubuntu/dists/resolute/main/binary-amd64/Packages.xz"
printf 'custom\n' >"$tmp/custom/ubuntu/custom-ok"

start_server "$tmp/bad" "$tmp/bad.port"
bad_url="http://127.0.0.1:$server_port/ubuntu"
start_server "$tmp/good" "$tmp/good.port"
good_url="http://127.0.0.1:$server_port/ubuntu"
start_server "$tmp/custom" "$tmp/custom.port"
custom_url="http://127.0.0.1:$server_port/ubuntu"

printf 'VERSION_CODENAME=resolute\n' >"$tmp/os-release"
export T3_SANDBOX_OS_RELEASE="$tmp/os-release"
export T3_SANDBOX_APT_CONF="$tmp/apt.conf.d/99ci-retries"
export T3_SANDBOX_APT_LISTS="$tmp/lists"
mkdir -p "$tmp/lists/partial" "$tmp/bin"

# Stub apt-get that fetches Packages.xz from every configured source URI.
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

# Stub apt-get that stalls during --download-only when a configured URI fails.
cat >"$tmp/bin/real-apt-stall" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ " $* " == *" --download-only "* ]]; then
  uris=$(sed -n 's/^[[:space:]]*URIs:[[:space:]]*//p' "$T3_SANDBOX_APT_SOURCES")
  for u in $uris; do
    curl -fsS --max-time 2 "${u%/}/dists/resolute/main/binary-amd64/Packages.xz" >/dev/null || sleep 5
  done
fi
EOF
chmod +x "$tmp/bin/real-apt" "$tmp/bin/real-apt-stall"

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

# 2. install fails over from a 404 mirror, handles options before `install`, and clears stale lists.
sed -i "s|^URIs:.*|URIs: $bad_url|" "$sources"
touch "$tmp/lists/stale_Packages" "$tmp/lists/lock" "$tmp/lists/partial/half"
T3_SANDBOX_REAL_APT="$tmp/bin/real-apt" \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" -o DPkg::Lock::Timeout=600 install -yq --no-install-recommends xxd vim 2>/dev/null ||
  fail "install didn't fail over from a 404 mirror"
[[ ! -e $tmp/lists/stale_Packages && ! -e $tmp/lists/partial/half ]] || fail "stale apt lists weren't cleared"
[[ -e $tmp/lists/lock ]] || fail "apt lists lock file was deleted"

# 3. install fails over when --download-only stalls past the download timeout.
sed -i "s|^URIs:.*|URIs: $bad_url|" "$sources"
T3_SANDBOX_REAL_APT="$tmp/bin/real-apt-stall" \
  T3_SANDBOX_APT_DOWNLOAD_TIMEOUT=1 \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/test/ci-apt-get.sh" install -yq xxd vim 2>/dev/null ||
  fail "install didn't fail over from a stalled download"

# 4. Legacy one-line /etc/apt/sources.list format works end-to-end.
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

# 5. Custom non-Ubuntu mirrors are untouched by configure.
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

# 6. Non-update/install subcommands pass straight through.
T3_SANDBOX_REAL_APT="$tmp/bin/real-apt" \
  T3_SANDBOX_APT_SOURCES="$sources" \
  bash "$repo/test/ci-apt-get.sh" clean || fail "clean didn't pass through"

echo apt-mirror-ok
