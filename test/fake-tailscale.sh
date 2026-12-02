#!/bin/sh
# Tailscale signed in to a tailnet, for test/host-setup.sh: the test sandbox
# has no Tailscale login. Answers only `tailscale status --json`.
echo '{"Self":{"DNSName":"test-sandbox.example.ts.net."}}'
