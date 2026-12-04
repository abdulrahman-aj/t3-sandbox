#!/bin/sh
# A systemd user environment generator (linked by provision.sh): the user
# manager passes this PATH and T3_SANDBOX to T3 and every other user unit.
# shellcheck disable=SC1091 # linted on its own
. "$(dirname "$(readlink -f "$0")")/path.sh"
echo "PATH=$PATH"
echo "T3_SANDBOX=$T3_SANDBOX"
