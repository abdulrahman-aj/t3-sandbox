#!/usr/bin/env bash
# Sourced by up and doctor so both check the current host's render nodes.
render_nodes=()
for node in /dev/dri/renderD*; do
  [[ ${node##*/} =~ ^renderD[0-9]+$ && -c $node ]] && render_nodes+=("$node")
done

render_nodes_work() {
  local probe paths
  # The instance's user manager has the groups that T3's agents inherit.
  # shellcheck disable=SC2016 # expanded in the sandbox
  probe='for node do [ -c "$node" ] && (exec 3<>"$node") || exit 1; done'
  printf -v paths ' %q' "${render_nodes[@]}"
  incus exec "$1" -- su - agent -c "systemd-run --user --wait --pipe --quiet sh -c $(printf %q "$probe") sh$paths"
}
