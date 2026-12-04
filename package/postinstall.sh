#!/bin/sh
# After install and upgrade: enable the stay-awake service, and (re)start it
# so it runs the new version. Without a running systemd (a container build or
# chroot) enabling is all that can happen, and must not fail the install.
set -e
systemctl enable t3-sandbox-stay-awake.service
# Global enablement takes effect when the user manager starts at login.
systemctl --global enable t3-sandbox-link.timer
if [ -d /run/systemd/system ]; then
  systemctl restart t3-sandbox-stay-awake.service
fi

# On upgrade only, say how to apply it, for hosts with no tray to say so.
# dpkg passes "configure" and the old version; rpm the number of installed
# versions, 2 on upgrade; pacman's post_upgrade the new and old versions,
# where its post_install passes only the new one.
case "${1-}" in
  configure) upgrade=${2-} ;;
  abort-*) upgrade= ;;
  2) upgrade=1 ;;
  *) upgrade=${2-} ;;
esac
if [ -n "$upgrade" ]; then
  echo "t3-sandbox upgraded: run t3-sandbox up as your user to apply it to the sandbox"
fi
