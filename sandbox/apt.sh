#!/usr/bin/env bash
# Configure Ubuntu apt mirrors and install packages with mirror failover.
# Ubuntu's default security.ubuntu.com round-robin backends lag behind archive
# syncs (returning 404 or "File has unexpected size"), and archive.ubuntu.com
# throttles some networks to under 100 kB/s. Probing picks the fastest healthy
# mirror for all suites; on failure, install clears stale lists and retries on
# the next mirror.
#
# Usage:
#   apt.sh configure
#   apt.sh install [--if-missing] [APT_GET_OPT...] -- PKG...
set -euo pipefail

sources=${T3_SANDBOX_APT_SOURCES:-/etc/apt/sources.list.d/ubuntu.sources}
conf=${T3_SANDBOX_APT_CONF:-/etc/apt/apt.conf.d/99t3-sandbox}
lists_dir=${T3_SANDBOX_APT_LISTS:-/var/lib/apt/lists}
os_release=${T3_SANDBOX_OS_RELEASE:-/etc/os-release}

# Full Ubuntu archive mirrors that serve all suites including -security, so
# main, updates and security stay on one consistent mirror. security.ubuntu.com
# stays last as a fallback if none of the primary mirrors work.
primary_mirrors=(
  http://azure.archive.ubuntu.com/ubuntu
  http://archive.ubuntu.com/ubuntu
  http://mirrors.edge.kernel.org/ubuntu
)
fallback_mirrors=(
  http://security.ubuntu.com/ubuntu
)
if [[ -n ${T3_SANDBOX_APT_MIRRORS:-} ]]; then
  read -r -a primary_mirrors <<<"${T3_SANDBOX_APT_MIRRORS//,/ }"
  fallback_mirrors=()
fi

all_mirrors=("${primary_mirrors[@]}" "${fallback_mirrors[@]}")

write_apt_conf() {
  local dir
  dir=$(dirname "$conf")
  [[ -d $dir ]] || mkdir -p "$dir"
  cat >"$conf" <<'EOF'
Acquire::Retries "3";
Acquire::http::Timeout "30";
Acquire::https::Timeout "30";
EOF
}

# Only manage ubuntu.sources when every URI in it is one of Ubuntu's default or
# managed mirrors, so a user's custom mirror stays untouched.
is_managed_sources() {
  local uri known matched
  [[ -f $sources ]] || return 1
  local uris=()
  mapfile -t uris < <(sed -n 's/^[[:space:]]*URIs:[[:space:]]*//p' "$sources")
  ((${#uris[@]} > 0)) || return 1
  for uri in "${uris[@]}"; do
    uri=${uri%/}
    matched=
    for known in "${all_mirrors[@]}" http://archive.ubuntu.com/ubuntu http://security.ubuntu.com/ubuntu; do
      if [[ $uri == "${known%/}" ]]; then
        matched=1
        break
      fi
    done
    [[ -n $matched ]] || return 1
  done
}

current_uris() {
  sed -n 's/^[[:space:]]*URIs:[[:space:]]*//p' "$sources" | sed 's:/*$::' | sort -u
}

set_mirror() {
  local mirror=${1%/} tmp
  tmp=$(mktemp "${sources}.XXXXXX")
  sed "s|^[[:space:]]*URIs:[[:space:]].*|URIs: $mirror|" "$sources" >"$tmp"
  chmod 0644 "$tmp"
  mv "$tmp" "$sources"
}

codename() {
  local c=
  if [[ -r $os_release ]]; then
    c=$(sed -n 's/^VERSION_CODENAME=//p' "$os_release" | tr -d '"' | head -1)
  fi
  echo "${c:-resolute}"
}

fetch_probe() {
  local url=$1 out=$2
  if command -v curl >/dev/null 2>&1; then
    curl -fsS --max-time 3 -o "$out" "$url" >/dev/null 2>&1
  elif [[ -x /usr/lib/apt/apt-helper ]]; then
    timeout 4 /usr/lib/apt/apt-helper \
      -o Acquire::http::Timeout=3 -o Acquire::https::Timeout=3 \
      download-file "$url" "$out" >/dev/null 2>&1
  else
    return 1
  fi
}

# Rank primary mirrors by latency against <codename>-security/InRelease so the
# closest healthy mirror goes first; non-responding mirrors stay at the end.
rank_mirrors() {
  local suite tmp i m pids=() results=() failed=()
  suite="$(codename)-security"
  tmp=$(mktemp -d)
  for i in "${!primary_mirrors[@]}"; do
    m=${primary_mirrors[$i]%/}
    (
      start=$(date +%s%3N 2>/dev/null || echo 0)
      if fetch_probe "$m/dists/$suite/InRelease" "$tmp/body-$i" && [[ -s $tmp/body-$i ]]; then
        end=$(date +%s%3N 2>/dev/null || echo 0)
        printf '%08d %s\n' "$((end - start))" "$m" >"$tmp/ok-$i"
      fi
    ) &
    pids+=($!)
  done
  for i in "${pids[@]}"; do wait "$i" || true; done

  local ok_files=()
  shopt -s nullglob
  ok_files=("$tmp"/ok-*)
  shopt -u nullglob
  if ((${#ok_files[@]} > 0)); then
    mapfile -t results < <(sort -n "${ok_files[@]}" | awk '{ print $2 }')
  fi
  for m in "${primary_mirrors[@]}"; do
    m=${m%/}
    if [[ " ${results[*]} " != *" $m "* ]]; then
      failed+=("$m")
    fi
  done
  rm -rf "$tmp"

  for m in "${results[@]}" "${failed[@]}" "${fallback_mirrors[@]}"; do
    [[ -n $m ]] && printf '%s\n' "${m%/}"
  done
}

clear_lists() {
  [[ -d $lists_dir ]] || return 0
  find "$lists_dir" -maxdepth 1 -type f ! -name lock -delete 2>/dev/null || true
  if [[ -d $lists_dir/partial ]]; then
    find "$lists_dir/partial" -mindepth 1 -delete 2>/dev/null || true
  fi
}

configure() {
  write_apt_conf
  is_managed_sources || return 0
  # Already pinned to a single non-security mirror from a previous run.
  local uris=()
  mapfile -t uris < <(current_uris)
  if ((${#uris[@]} == 1)) && [[ ${uris[0]} != "http://security.ubuntu.com/ubuntu" ]]; then
    return 0
  fi
  local ranked=()
  mapfile -t ranked < <(rank_mirrors)
  ((${#ranked[@]} > 0)) && set_mirror "${ranked[0]}"
}

install_pkgs() {
  local if_missing=0 apt_opts=() pkgs=() seen_sep=0
  while (($#)); do
    if ((seen_sep)); then
      pkgs+=("$1")
    else
      case $1 in
        --if-missing) if_missing=1 ;;
        --) seen_sep=1 ;;
        *) apt_opts+=("$1") ;;
      esac
    fi
    shift
  done
  ((${#pkgs[@]} > 0)) || return 0

  if ((if_missing)); then
    local installed
    installed=$(dpkg-query -W -f '${db:Status-Status}\n' "${pkgs[@]}" 2>/dev/null | grep -cx installed || true)
    ((installed == ${#pkgs[@]})) && return 0
  fi

  write_apt_conf

  local try_mirrors=()
  if is_managed_sources; then
    local current=() ranked=() m
    mapfile -t current < <(current_uris)
    if ((${#current[@]} == 1)) && [[ ${current[0]} != "http://security.ubuntu.com/ubuntu" ]]; then
      # Already configured to a single healthy mirror; try it first without re-probing,
      # and fall back to the remaining mirrors if it fails.
      try_mirrors+=("${current[0]}")
      for m in "${all_mirrors[@]}"; do
        m=${m%/}
        [[ " ${try_mirrors[*]} " == *" $m "* ]] || try_mirrors+=("$m")
      done
    else
      mapfile -t ranked < <(rank_mirrors)
      try_mirrors=("${ranked[@]}")
    fi
  else
    # Custom user sources: keep them untouched, just retry transient failures.
    try_mirrors=("" "" "")
  fi

  local idx=0 mirror
  for mirror in "${try_mirrors[@]}"; do
    idx=$((idx + 1))
    if [[ -n $mirror ]]; then
      set_mirror "$mirror"
    fi
    if ((idx > 1)); then
      clear_lists
      echo "t3-sandbox: retrying apt${mirror:+ with mirror $mirror} (attempt $idx/${#try_mirrors[@]})..." >&2
    fi
    if apt-get -o APT::Update::Error-Mode=any update -q &&
      DEBIAN_FRONTEND=noninteractive apt-get install -y "${apt_opts[@]}" "${pkgs[@]}"; then
      return 0
    fi
    [[ -n $mirror ]] || sleep 3
  done
  return 1
}

case ${1:-} in
  configure) configure ;;
  install) shift; install_pkgs "$@" ;;
  *)
    echo "usage: apt.sh configure | install [--if-missing] [APT_GET_OPT...] -- PKG..." >&2
    exit 2
    ;;
esac
