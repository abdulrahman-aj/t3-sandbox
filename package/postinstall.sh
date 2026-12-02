#!/bin/sh
# After install and upgrade: enable the stay-awake service, and (re)start it
# so it runs the new version. Without a running systemd (a container build or
# chroot) enabling is all that can happen, and must not fail the install.
set -e
systemctl enable t3-sandbox-stay-awake.service
if [ -d /run/systemd/system ]; then
  systemctl restart t3-sandbox-stay-awake.service
fi
