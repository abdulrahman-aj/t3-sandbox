#!/usr/bin/env bash
# Prepare a GitHub Actions Ubuntu runner for test/host-setup.sh: Incus able
# to run VMs. The runner's free disk fits the test VM (df below shows it), so
# nothing preinstalled is deleted; that took over 3 minutes per job.
set -euo pipefail

# The runner's /dev/kvm is root-only.
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' |
  sudo tee /etc/udev/rules.d/99-kvm.rules >/dev/null
sudo udevadm control --reload-rules
sudo udevadm trigger --name-match=kvm

# The packages download into a directory the workflow caches between runs: a
# runner's Ubuntu mirror sometimes serves them at under 100 kB/s, which once
# took 13 minutes. autoclean drops versions the mirror no longer has, so the
# cache doesn't grow with each update.
debs=$HOME/.cache/ci-apt
mkdir -p "$debs/partial"
sudo bash "$(dirname "$0")/ci-apt-get.sh" configure
sudo apt-get -o Acquire::Retries=3 -o Acquire::http::Timeout=30 update -q
install() {
  sudo apt-get install -yq -o Acquire::Retries=3 -o Acquire::http::Timeout=30 \
    -o Dir::Cache::archives="$debs" incus qemu-system-x86 ovmf
}
# apt trusts a cached deb whose size matches, so a damaged one fails dpkg on
# every run that restores it. Retrying once with an empty cache downloads afresh.
install || { sudo rm -f "$debs"/*.deb; install; }
sudo apt-get autoclean -q -o Dir::Cache::archives="$debs"
# apt's lock file is root-only, which the cache upload can't read.
sudo rm -rf "$debs/lock" "$debs/partial"
sudo incus admin init --auto
# Docker's FORWARD policy drops traffic from Incus's bridge.
sudo iptables -P FORWARD ACCEPT
df -h / | tail -1
