#!/bin/sh
# Disable the units only on removal. An rpm upgrade runs this for the old package after the new
# one's postinstall, with $1=1; dpkg passes "upgrade". pacman runs it only on
# removal.
case "${1-}" in
  1 | upgrade | failed-upgrade) exit 0 ;;
esac
systemctl disable --now t3-sandbox-stay-awake.service || true

systemctl --global disable t3-sandbox-link.timer || true
# A user manager can still have the globally enabled timer loaded.
for bus in /run/user/*/bus; do
  [ -S "$bus" ] || continue
  uid=${bus%/bus}
  systemctl --user --machine="${uid##*/}@.host" stop t3-sandbox-link.timer t3-sandbox-link.service || true
done
