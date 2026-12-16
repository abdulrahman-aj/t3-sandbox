#!/usr/bin/env bash
# CI-only Ubuntu apt wrapper and mirror helper. Never packaged or shipped to
# users; installed as /usr/local/bin/apt-get inside disposable CI sandboxes
# (via `prepare-image`) and used on Ubuntu CI host VMs (via `configure`).
#
# Probes full Ubuntu archive mirrors on Packages.xz (~1.5 MB, 3s timeout) so
# 128 kB/s throttled or 404 mirrors are skipped, and fails over across mirrors
# (clearing stale lists) when `apt-get update` or `apt-get install` fails or
# stalls mid-download.
#
# Usage:
#   ci-apt-get.sh prepare-image [ALIAS]   (on an Incus host: build CI sandbox image)
#   ci-apt-get.sh configure               (write retries + pick fastest Ubuntu mirror)
#   apt-get [ARGS...]                     (when invoked as /usr/local/bin/apt-get)
set -euo pipefail

real_apt=${T3_SANDBOX_REAL_APT:-/usr/bin/apt-get}
conf=${T3_SANDBOX_APT_CONF:-/etc/apt/apt.conf.d/99ci-retries}
lists_dir=${T3_SANDBOX_APT_LISTS:-/var/lib/apt/lists}
os_release=${T3_SANDBOX_OS_RELEASE:-/etc/os-release}

sources=${T3_SANDBOX_APT_SOURCES:-}
if [[ -z $sources ]]; then
  if [[ -s /etc/apt/sources.list.d/ubuntu.sources ]]; then
    sources=/etc/apt/sources.list.d/ubuntu.sources
  elif [[ -s /etc/apt/sources.list ]]; then
    sources=/etc/apt/sources.list
  fi
fi

primary_mirrors=(
  http://azure.archive.ubuntu.com/ubuntu
  http://us-west-2.ec2.archive.ubuntu.com/ubuntu
  http://us-east-1.ec2.archive.ubuntu.com/ubuntu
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

is_deb822() { [[ $sources == *.sources ]]; }

list_uris() {
  if is_deb822; then
    sed -n 's/^[[:space:]]*URIs:[[:space:]]*//p' "$sources"
  else
    awk '/^[[:space:]]*deb(-src)?[[:space:]]/ {
      for (i = 2; i <= NF; i++) if ($i ~ /^https?:\/\//) { print $i; break }
    }' "$sources"
  fi
}

is_managed_sources() {
  local uri known matched
  [[ -n $sources && -f $sources ]] || return 1
  local uris=()
  mapfile -t uris < <(list_uris)
  ((${#uris[@]} > 0)) || return 1
  for uri in "${uris[@]}"; do
    uri=${uri%/}
    matched=
    for known in "${all_mirrors[@]}" http://archive.ubuntu.com/ubuntu http://security.ubuntu.com/ubuntu mirror+file:/etc/apt/apt-mirrors.txt; do
      if [[ $uri == "${known%/}" ]]; then
        matched=1
        break
      fi
    done
    [[ -n $matched ]] || return 1
  done
}

current_uris() { list_uris | sed 's:/*$::' | sort -u; }

set_mirror() {
  local mirror=${1%/} tmp
  tmp=$(mktemp "${sources}.XXXXXX")
  if is_deb822; then
    sed "s|^[[:space:]]*URIs:[[:space:]].*|URIs: $mirror|" "$sources" >"$tmp"
  else
    awk -v m="$mirror" '/^[[:space:]]*deb(-src)?[[:space:]]/ {
      for (i = 2; i <= NF; i++) if ($i ~ /^https?:\/\//) { $i = m; break }
    } { print }' "$sources" >"$tmp"
  fi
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

# Rank primary mirrors by real download speed against Packages.xz (~1.5 MB):
# a 128 kB/s throttled mirror takes >11s and times out in 3s.
rank_mirrors() {
  local arch path tmp i m pids=() results=() failed=()
  arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
  path="dists/$(codename)/main/binary-$arch/Packages.xz"
  tmp=$(mktemp -d)
  for i in "${!primary_mirrors[@]}"; do
    m=${primary_mirrors[$i]%/}
    (
      start=$(date +%s%3N 2>/dev/null || echo 0)
      if fetch_probe "$m/$path" "$tmp/body-$i" && [[ -s $tmp/body-$i ]]; then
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
  local uris=()
  mapfile -t uris < <(current_uris)
  if ((${#uris[@]} == 1)) && [[ ${uris[0]} != "http://security.ubuntu.com/ubuntu" && ${uris[0]} != "mirror+file:/etc/apt/apt-mirrors.txt" ]]; then
    return 0
  fi
  local ranked=()
  mapfile -t ranked < <(rank_mirrors)
  if ((${#ranked[@]} > 0)); then
    set_mirror "${ranked[0]}"
    echo "ci-apt: using mirror ${ranked[0]} ($sources)" >&2
  fi
}

build_try_mirrors() {
  try_mirrors=()
  if is_managed_sources; then
    local current=() ranked=() m
    mapfile -t current < <(current_uris)
    if ((${#current[@]} == 1)) && [[ ${current[0]} != "http://security.ubuntu.com/ubuntu" && ${current[0]} != "mirror+file:/etc/apt/apt-mirrors.txt" ]]; then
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
    try_mirrors=("" "" "")
  fi
}

run_update() {
  configure
  build_try_mirrors
  local idx=0 mirror cmd=()
  for mirror in "${try_mirrors[@]}"; do
    idx=$((idx + 1))
    [[ -z $mirror ]] || set_mirror "$mirror"
    if ((idx > 1)); then
      clear_lists
      echo "ci-apt: retrying apt-get update${mirror:+ with $mirror} ($idx/${#try_mirrors[@]})..." >&2
    fi
    cmd=("$real_apt" -o APT::Update::Error-Mode=any "$@")
    if ((idx < ${#try_mirrors[@]})); then
      cmd=(timeout 60 "${cmd[@]}")
    fi
    if "${cmd[@]}"; then
      return 0
    fi
    [[ -n $mirror ]] || sleep 3
  done
  return 1
}

run_install() {
  local arg download_only=0 local_deb=0
  for arg in "$@"; do
    case $arg in
      --no-download | -s | --simulate | --just-print | --dry-run) exec "$real_apt" "$@" ;;
      -d | --download-only) download_only=1 ;;
      *.deb) local_deb=1 ;;
    esac
  done
  configure
  build_try_mirrors
  local idx=0 mirror dl_timeout=${T3_SANDBOX_APT_DOWNLOAD_TIMEOUT:-90} dl_cmd=() upd_cmd=()
  for mirror in "${try_mirrors[@]}"; do
    idx=$((idx + 1))
    [[ -z $mirror ]] || set_mirror "$mirror"
    if ((idx > 1)); then
      clear_lists
      echo "ci-apt: retrying apt-get install${mirror:+ with $mirror} ($idx/${#try_mirrors[@]})..." >&2
      upd_cmd=("$real_apt" -o APT::Update::Error-Mode=any update -q)
      if ((idx < ${#try_mirrors[@]})); then
        upd_cmd=(timeout 60 "${upd_cmd[@]}")
      fi
      "${upd_cmd[@]}" || continue
    fi
    if ((download_only)); then
      dl_cmd=("$real_apt" "$@")
    else
      dl_cmd=("$real_apt" --download-only "$@")
    fi
    if ((idx < ${#try_mirrors[@]})); then
      dl_cmd=(timeout "$dl_timeout" "${dl_cmd[@]}")
    fi
    if "${dl_cmd[@]}"; then
      # Retry only index updates and downloads; once all .debs are fetched,
      # run dpkg/postinst once and propagate its exit status unchanged.
      ((download_only)) && return 0
      if ((local_deb)); then
        # apt-get --no-download rejects local .deb paths; dependencies are
        # already cached in /var/cache/apt/archives from --download-only above.
        exec "$real_apt" "$@"
      fi
      exec "$real_apt" --no-download "$@"
    fi
    [[ -n $mirror ]] || sleep 3
  done
  return 1
}

prepare_image() {
  local alias=${1:?usage: ci-apt-get.sh prepare-image ALIAS}
  if incus image info "$alias" >/dev/null 2>&1; then
    echo "ci-apt: image alias $alias already exists" >&2
    return 1
  fi
  # Global so the EXIT trap still sees it after prepare_image returns under set -u.
  prep="ci-apt-prep-$$"
  incus init images:ubuntu/26.04 "$prep" </dev/null
  trap 'incus delete --force "$prep" >/dev/null 2>&1 || true' EXIT
  incus file push --create-dirs --mode=0755 "$0" "$prep/usr/local/bin/apt-get" </dev/null
  incus publish "$prep" --alias "$alias" --compression=none </dev/null
}

parse_subcmd() {
  while (($#)); do
    case $1 in
      update | install) echo "$1"; return ;;
      -o | --option | -c | --config-file | -t | --target-release | -a | --host-architecture)
        shift 2 || break ;;
      -*) shift ;;
      *) break ;;
    esac
  done
}

case ${1:-} in
  prepare-image) shift; prepare_image "$@" ;;
  configure) configure ;;
  *)
    case $(parse_subcmd "$@") in
      update) run_update "$@" ;;
      install) run_install "$@" ;;
      *) exec "$real_apt" "$@" ;;
    esac
    ;;
esac
