#!/bin/sh
# A host's opencode that has an OpenCode Go key, for test/host-setup.sh.
case "$*" in
  "auth list") echo "OpenCode Go  OpenCode Go  stored" ;;
  "auth export OpenCode Go")
    echo '[{"id":"cred_0testsandboxfakekey0000000","integrationID":"opencode-go","label":"OpenCode Go","active":true,"value":{"type":"key","key":"not-a-real-key"}}]'
    ;;
  *) exit 1 ;;
esac
