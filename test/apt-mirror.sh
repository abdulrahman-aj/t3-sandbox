#!/usr/bin/env bash
# sandbox/apt.sh picks a healthy mirror when one returns 404, fails over and
# clears stale lists when apt-get fails on the active mirror, skips apt-get
# when packages are already installed, and leaves custom user mirrors alone.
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

# Start a local HTTP server serving $1 on a free port, printing the port.
start_server() {
  local dir=$1 log=$2 port=
  python3 "$repo/test/mirror-server.py" "$dir" >"$log" 2>&1 &
  pids+=($!)
  for _ in $(seq 50); do
    port=$(sed -n 's/^port //p' "$log")
    [[ -n $port ]] && break
    sleep 0.1
  done
  [[ -n $port ]] || fail "server for $dir didn't start"
  echo "$port"
}

mkdir -p "$tmp/bad" "$tmp/good/ubuntu/dists/resolute/main/binary-amd64"
printf 'Package: xxd\n' >"$tmp/good/ubuntu/dists/resolute/main/binary-amd64/Packages.xz"
bad_port=$(start_server "$tmp/bad" "$tmp/bad.port")
good_port=$(start_server "$tmp/good" "$tmp/good.port")
bad_url="http://127.0.0.1:$bad_port/ubuntu"
good_url="http://127.0.0.1:$good_port/ubuntu"

printf 'VERSION_CODENAME=resolute\n' >"$tmp/os-release"
export T3_SANDBOX_OS_RELEASE="$tmp/os-release"
export T3_SANDBOX_APT_CONF="$tmp/apt.conf.d/99t3-sandbox"
export T3_SANDBOX_APT_LISTS="$tmp/lists"
mkdir -p "$tmp/lists/partial"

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

# 1. configure probes mirrors in parallel and picks the healthy one over a 404 mirror.
sources=$tmp/ubuntu.sources
write_stock_sources "$sources"
T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/sandbox/apt.sh" configure
grep -qx "URIs: $good_url" "$sources" || fail "configure didn't pick the healthy mirror: $(cat "$sources")"
! grep -q "$bad_url" "$sources" || fail "configure kept the 404 mirror"
grep -q 'Acquire::Retries "3";' "$T3_SANDBOX_APT_CONF" || fail "missing Acquire::Retries"

# 2. install fails over when the active mirror returns 404 / exit 100 and clears stale lists,
#    and also fails over when --download-only stalls past the download timeout.
mkdir -p "$tmp/bin"
cat >"$tmp/bin/dpkg-query" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat >"$tmp/bin/apt-get" <<EOF
#!/usr/bin/env bash
if grep -q "$bad_url" "$sources"; then
  echo "E: Failed to fetch $bad_url/pool/main/v/vim/xxd.deb  404  Not Found" >&2
  exit 100
fi
exit 0
EOF
chmod +x "$tmp/bin/dpkg-query" "$tmp/bin/apt-get"

sed -i "s|^URIs:.*|URIs: $bad_url|" "$sources"
touch "$tmp/lists/stale_Packages" "$tmp/lists/lock" "$tmp/lists/partial/half"
PATH="$tmp/bin:$PATH" \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/sandbox/apt.sh" install --if-missing -- xxd vim 2>/dev/null
grep -qx "URIs: $good_url" "$sources" || fail "install didn't switch to the healthy mirror"
[[ ! -e $tmp/lists/stale_Packages && ! -e $tmp/lists/partial/half ]] || fail "stale apt lists weren't cleared"
[[ -e $tmp/lists/lock ]] || fail "apt lists lock file was deleted"

# 2b. install fails over when --download-only stalls (simulated throttled mirror).
cat >"$tmp/bin/apt-get" <<EOF
#!/usr/bin/env bash
if [[ " \$* " == *" --download-only "* ]] && grep -q "$bad_url" "$sources"; then
  sleep 5
fi
exit 0
EOF
chmod +x "$tmp/bin/apt-get"
sed -i "s|^URIs:.*|URIs: $bad_url|" "$sources"
PATH="$tmp/bin:$PATH" \
  T3_SANDBOX_APT_DOWNLOAD_TIMEOUT=1 \
  T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/sandbox/apt.sh" install --if-missing -- xxd vim 2>/dev/null
grep -qx "URIs: $good_url" "$sources" || fail "install didn't fail over from stalled download"

# 3. --if-missing skips apt-get completely when all packages are already installed.
cat >"$tmp/bin/dpkg-query" <<'EOF'
#!/usr/bin/env bash
printf 'installed\ninstalled\n'
EOF
cat >"$tmp/bin/apt-get" <<'EOF'
#!/usr/bin/env bash
echo "apt-get should not run when all packages are installed" >&2
exit 1
EOF
chmod +x "$tmp/bin/dpkg-query" "$tmp/bin/apt-get"
PATH="$tmp/bin:$PATH" \
  T3_SANDBOX_APT_SOURCES="$sources" \
  bash "$repo/sandbox/apt.sh" install --if-missing -- xxd vim

# 4. Legacy one-line /etc/apt/sources.list format (used by linuxcontainers images).
legacy=$tmp/sources.list
cat >"$legacy" <<'EOF'
# comment line
deb http://archive.ubuntu.com/ubuntu resolute main restricted universe multiverse
deb http://archive.ubuntu.com/ubuntu resolute-updates main restricted universe multiverse
deb http://security.ubuntu.com/ubuntu resolute-security main restricted universe multiverse
EOF
T3_SANDBOX_APT_SOURCES="$legacy" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/sandbox/apt.sh" configure 2>/dev/null
grep -qx "deb $good_url resolute main restricted universe multiverse" "$legacy" ||
  fail "configure didn't rewrite legacy sources.list: $(cat "$legacy")"
! grep -q "security.ubuntu.com" "$legacy" || fail "configure kept security.ubuntu.com in sources.list"

# 5. Custom non-Ubuntu user mirrors are never overwritten by configure.
cat >"$sources" <<'EOF'
Types: deb
URIs: http://apt.corp.example/ubuntu
Suites: resolute resolute-security
Components: main
EOF
T3_SANDBOX_APT_SOURCES="$sources" \
  T3_SANDBOX_APT_MIRRORS="$bad_url,$good_url" \
  bash "$repo/sandbox/apt.sh" configure
grep -qx 'URIs: http://apt.corp.example/ubuntu' "$sources" || fail "configure overwrote a custom mirror"

echo apt-mirror-ok
