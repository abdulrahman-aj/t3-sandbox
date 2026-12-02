#!/bin/sh
# Stop and disable the stay-awake service, which releases its inhibitor, but
# only on removal. An rpm upgrade runs this for the old package after the new
# one's postinstall, with $1=1; dpkg passes "upgrade". pacman runs it only on
# removal.
case "${1-}" in
  1 | upgrade | failed-upgrade) exit 0 ;;
esac
systemctl disable --now t3-sandbox-stay-awake.service || true
