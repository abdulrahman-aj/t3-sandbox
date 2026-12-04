#!/bin/sh
# Simulate a user bus and flag changes to its manager.
set -eu

case "$2" in
  show-environment) [ "$TEST_USER_BUS" = up ] ;;
  *) touch "$TEST_ACTIVATED" ;;
esac
