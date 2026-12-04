#!/bin/sh
# Model whether a live manager can start a newly installed user timer.
set -eu

[ "$1" = --user ]
shift
case "$1" in
  show-environment) [ "$TEST_USER_BUS" = up ] ;;
  link)
    [ "$TEST_USER_BUS" = up ] && [ -f "$2" ] || exit 1
    touch "$TEST_MANAGER/service-linked" ;;
  enable)
    [ "$TEST_USER_BUS" = up ] && [ -f "$TEST_MANAGER/service-linked" ] && [ -f "$3" ] || exit 1
    touch "$TEST_MANAGER/timer-enabled"
    if [ "$2" = --now ]; then
      touch "$TEST_MANAGER/timer-started"
    fi ;;
  *) exit 1 ;;
esac
