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
  against deliberate prompt injection. `T3_SANDBOX_VMS=1` adds the host's KVM code to what the sandbox can reach.
  `--vm` gives a real boundary at the cost of memory that grows to its cap and stays there; `T3_SANDBOX_VMS` would
  then need nested KVM on the host (the `nested` parameter of `kvm_intel` or `kvm_amd`).
- [ ] **Desktop computer use.** v1 has T3's headless browser. Next: an on-demand XFCE desktop on a virtual display,
  watched through noVNC over Tailscale.
- [ ] **Availability.** The sandbox is down while the host is off or booted into another OS. A hosted VM fixes that for
  a monthly fee.
- [ ] **macOS hosts.** Incus is Linux-only. Colima's `--runtime incus` runs it in a small VM that the macOS `incus`
  client drives, so a Mac path changes only `host/setup.sh`, `host/uninstall.sh` and the `incus-admin` group logic
  in `bin/t3-sandbox`, plus a Homebrew tap; the scripts must also run on macOS's bash 3.2 and BSD tools, or the tap
  depends on GNU ones. Deferred: no one needs it yet, and only a real Mac can test it, since GitHub's Apple Silicon
  runners can't nest VMs. Unknowns: Colima's storage driver (copy-on-write snapshots?) and Tailscale in the nested
  container.
- [ ] **Disk limit.** On a host whose `/var/lib` is on btrfs, the sandbox's pool shares that filesystem with no cap,
  so an agent filling it would break the host too, and snapshots keep deleted data for two weeks. Revisit with
  a bigger NVMe; the fixed-size pool file that non-btrfs hosts get is the fix.
- [ ] **Snapshot client hang.** On 2026-11-30, `incus snapshot create` sometimes hung for minutes, even with the
  sandbox idle, while the daemon listed no operation. Other snapshots in the same 20 minutes took 0.04s. Only
  `t3-sandbox snapshot` calls it now; the daily snapshot is the daemon's own. Find the cause in the daemon's log
  (`/var/log/incus/incusd.log`, needs root) the next time it happens.
- [ ] **Off-host backups.** Snapshots live on the host's disk only. Pushed Git work is the only off-host copy.
- [ ] **Sandbox-specific agent-config.** The sandbox gets the same `global/AGENTS.md` and skills as other machines,
  including the fleet and delegation rules. A `hosts/<sandbox name>/` overlay in agent-config could tailor them.
- [ ] **Hermes.** Dropped from this project's scope; see the archived agent-vm repo for the earlier attempt.
- [ ] **Multiple subscriptions.** CLIProxyAPI could pool several provider subscriptions; carried over from
  agent-vm.
