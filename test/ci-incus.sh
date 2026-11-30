#!/usr/bin/env bash
# Prepare a GitHub Actions Ubuntu runner for test/host-setup.sh: Incus able
# to run VMs, with room for one.
set -euo pipefail

# Preinstalled toolchains the test never uses; the VM needs the disk.
sudo rm -rf /usr/local/lib/android /opt/hostedtoolcache /usr/share/dotnet /opt/ghc
# The runner's /dev/kvm is root-only.
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' |
  sudo tee /etc/udev/rules.d/99-kvm.rules >/dev/null
sudo udevadm control --reload-rules
sudo udevadm trigger --name-match=kvm

sudo apt-get update -q
sudo apt-get install -yq --no-install-recommends incus qemu-system-x86 ovmf
sudo incus admin init --auto
# Docker's FORWARD policy drops traffic from Incus's bridge.
sudo iptables -P FORWARD ACCEPT
df -h / | tail -1
