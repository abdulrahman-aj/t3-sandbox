# TODO

Deferred decisions, each with the reason it was deferred. Remove an entry once it's decided.

- [ ] **GitHub token.** The sandbox gets a copy of the host's token, which reaches every repo. It's stored in the
  sandbox's `gh` config and kept in its snapshots. Switch to a fine-grained PAT limited to chosen repos if agents
  start handling untrusted input.
- [ ] **LAN access.** The sandbox can reach the host and the home LAN. An Incus network ACL that blocks private
  ranges (keeping internet and Tailscale) takes a few lines.
- [ ] **Tailnet access.** The sandbox joins the tailnet as your own device, so tailnet policy lets it reach your other
  devices like any of them. Tagging it (e.g. `tag:sandbox`) with inbound-only grants would stop that.
- [ ] **Kernel boundary.** A container shares the host's kernel. That's fine against agent mistakes and weaker
  against deliberate prompt injection. `--vm` gives a real boundary at the cost of memory that grows to its cap and
  stays there.
- [ ] **Desktop computer use.** v1 has T3's headless browser. Next: an on-demand XFCE desktop on a virtual display,
  watched through noVNC over Tailscale.
- [ ] **Availability.** The sandbox is down while the host is off or booted into another OS. A hosted VM fixes that for
  a monthly fee.
- [ ] **Disk limit.** The sandbox's pool shares the host's root filesystem with no cap, so an agent
  filling it would break the host too, and snapshots keep deleted data for two weeks. Revisit with a
  bigger NVMe, or move to a fixed-size pool.
- [ ] **Snapshot client hang.** On 2026-11-30, `incus snapshot create` sometimes hung for minutes, even with the
  sandbox idle, while the daemon listed no operation. Other snapshots in the same 20 minutes took 0.04s. Only
  `make snapshot` calls it now; the daily snapshot is the daemon's own. Find the cause in the daemon's log
  (`/var/log/incus/incusd.log`, needs root) the next time it happens.
- [ ] **Other host distros.** Only `host/setup.sh` and `host/uninstall.sh` are Arch-specific (`pacman`), plus the
  btrfs root that `host/preseed.yaml` expects. Debian 13, Ubuntu 24.04+ and Fedora package `incus`, and NixOS
  has `virtualisation.incus.enable`. A host without btrfs could use a fixed-size loop-file btrfs pool, which
  would also settle the disk limit. Wait for a real non-Arch host.
- [ ] **Off-host backups.** Snapshots live on the host's disk only. Pushed Git work is the only off-host copy.
- [ ] **Sandbox-specific agent-config.** The sandbox gets the same `global/AGENTS.md` and skills as other machines,
  including the fleet and delegation rules. A `hosts/<sandbox name>/` overlay in agent-config could tailor them.
- [ ] **Hermes.** Dropped from this project's scope; see the archived agent-vm repo for the earlier attempt.
- [ ] **Multiple subscriptions.** CLIProxyAPI could pool several provider subscriptions; carried over from
  agent-vm.
