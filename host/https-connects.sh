#!/usr/bin/env bash
# Whether this host opens a TCP connection to URL's host and port, straight
# there: exit 0 if it does, 1 if it doesn't, 2 if curl gave no measurement.
# A TCP connection lets the readiness check distinguish a reachable host
# from a working HTTP server.
# --noproxy, because through a proxy time_connect measures the proxy, and
# --disable (first) so a ~/.curlrc can't change that either.
# Usage: https-connects.sh URL
set -uo pipefail

url=${1:?usage: https-connects.sh URL}
t=$(curl --disable -s -o /dev/null --noproxy '*' --connect-timeout 5 --max-time 10 -w '%{time_connect}' "$url")
[[ $t =~ ^[0-9]+(\.[0-9]+)?$ ]] || exit 2
awk -v t="$t" 'BEGIN { exit !(t > 0) }'
