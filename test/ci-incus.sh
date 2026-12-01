#!/usr/bin/env bash
# Prepare a GitHub Actions Ubuntu runner for test/host-setup.sh: Incus able
# to run VMs. The runner's free disk (about 70 GB of 145) fits the test VM,
# so nothing preinstalled is deleted; that took over 3 minutes per job.
set -euo pipefail

# The runner's /dev/kvm is root-only.
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' |
  sudo tee /etc/udev/rules.d/99-kvm.rules >/dev/null
sudo udevadm control --reload-rules
sudo udevadm trigger --name-match=kvm

sudo apt-get update -q
sudo apt-get install -yq incus qemu-system-x86 ovmf
sudo incus admin init --auto
# Docker's FORWARD policy drops traffic from Incus's bridge.
sudo iptables -P FORWARD ACCEPT
df -h / | tail -1
