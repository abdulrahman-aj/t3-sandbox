# TODO

Deferred decisions, each with the reason it was deferred. Remove an entry once it's decided.

- [ ] **GitHub token.** The sandbox gets a copy of the host's token, which reaches every repo. It's stored in the
  sandbox's `gh` config and kept in its snapshots. Switch to a fine-grained PAT limited to chosen repos if agents
  start handling untrusted input. Revisit mise's trust of every config under `/home/agent` then too: a cloned
  repo's `mise.toml` can then run commands (hooks, env scripts) without asking.
- [ ] **Kernel boundary.** A container shares the host's kernel. That's fine against agent mistakes and weaker
  against deliberate prompt injection. Every sandbox gets `/dev/kvm`, which adds the host's KVM code to what the
  sandbox can reach. `--vm` gives a real boundary at the cost of memory that grows to its cap and stays there; VMs in
  the sandbox would then need nested KVM on the host (the `nested` parameter of `kvm_intel` or `kvm_amd`).
- [ ] **Availability.** The sandbox is down while the host is off or booted into another OS. A hosted VM fixes that for
  a monthly fee.
- [ ] **macOS hosts.** Incus is Linux-only. Colima's `--runtime incus` runs it in a small VM that the macOS `incus`
  client drives, so a Mac path changes only `host/setup.sh`, `host/uninstall.sh` and the `incus-admin` group logic
  in `bin/t3-sandbox`, plus a Homebrew tap; the scripts must also run on macOS's bash 3.2 and BSD tools, or the tap
  depends on GNU ones. Deferred: no one needs it yet, and only a real Mac can test it, since GitHub's Apple Silicon
  runners can't nest VMs. Unknowns: Colima's storage driver (copy-on-write snapshots?) and Tailscale in the nested
  container.
- [ ] **Windows hosts.** A sandbox for when a dual-boot PC runs Windows: WSL2 with a Debian distro running the
  Linux package, set up by one PowerShell command. Design and spike plan in [docs/windows.md](docs/windows.md);
  it ships only if a real Windows 11 machine passes the KVM and start-at-boot gates.
- [ ] **T3 Connect.** The sandbox is reachable only over Tailscale: `up` runs `t3 up --no-lan --no-connect` and
  publishes T3 with Tailscale Serve. T3's own default for a new machine is T3 Connect, so users without Tailscale
  can't use the sandbox. A Connect-only mode would keep the sandbox off the tailnet entirely, which drops the tag,
  the tailnet policy edits, MagicDNS and HTTPS certificates and the second Tailscale login; the Incus ACL still
  blocks the LAN. In return, traffic goes through T3's relay, and anyone signed in to the user's T3 account can
  connect unless T3's approval for new devices is on. doctor, `isolated.sh`, the Windows boot task's Tailscale
  restart and the README all assume Tailscale. Deferred until after 0.2.1; first test `t3 up --headless --connect`
  in a sandbox.
- [ ] **Fresh-setup walkthrough.** CI can't run `t3-sandbox up` end to end, because its Tailscale and GitHub
  logins need a person. So the maintainer sets up a sandbox on a fresh machine, from installing the package to
  signing in every agent in T3: once on Linux, now that agents sign in from T3, and once on Windows when its
  installer exists. Each run passes only when they're satisfied with how smooth it was; each rough spot becomes a fix
  or an entry here.
- [ ] **Windows installer findings.** Found while setting up a sandbox on Windows 11 by hand.
  [docs/windows.md](docs/windows.md) should take them in before the installer is built:
  - Turn on Virtual Machine Platform with DISM, and install WSL from its MSI on GitHub, instead of `wsl --install`.
  - Start the w32time service and resync the clock, since a skewed clock breaks TLS. `t3-sandbox doctor` should
    check for clock skew.
  - tailscaled in the sandbox needs a restart after Windows sleeps.
- [ ] **One sandbox for both boots.** On a dual-boot PC, the same sandbox could start under Linux and under
  Windows, with the same files, T3 history, Tailscale identity and URL. Running agent turns would still stop at each
  reboot: resuming memory across hypervisors needs the same QEMU build and CPU features on both sides. Design: the
  Incus storage pool lives in a VHDX on the Windows partition; Windows attaches it to WSL with
  `wsl --mount --vhd ... --bare`, Linux with `qemu-nbd`, and each side imports the sandbox with `incus admin recover`.
  Needs a clean stop before each reboot, Windows Fast Startup and hibernation off, and a way to carry settings changed
  on one side to the other. Deferred until the Windows sandbox passes its gates in [docs/windows.md](docs/windows.md).
- [ ] **More in the tray.** Its first version left out Snapshot, Restore, Start and Stop, and a window to manage
  the sandbox, until someone needs them. A Stop on Windows has a catch: `keep-running.ps1` keeps the PC awake while
  the distro runs, even when the sandbox inside it is stopped, so Stop would also have to stop the distro, or the
  task would have to check the sandbox.
- [ ] **Off-host backups.** Snapshots live on the host's disk only. Pushed Git work is the only off-host copy.
- [ ] **Sandbox-specific agent-config.** The sandbox gets the same `global/AGENTS.md` and skills as other machines,
  including the fleet and delegation rules. The sandbox note and the `t3-sandbox` skill override those that send
  work elsewhere, but the fleet skills still load. A `hosts/<sandbox name>/` overlay in agent-config could leave
  them out.
- [ ] **Hermes.** Dropped from this project's scope; see the archived agent-vm repo for the earlier attempt.
- [ ] **Multiple subscriptions.** CLIProxyAPI could pool several provider subscriptions; carried over from
  agent-vm.
- [ ] **What T3 now does itself.** A review against T3 Code 0.1.13 found work this project could hand back to T3.
  Deferred because none of it blocks anything today, and the Serve change needs the tests below:
  - `host/t3-ready.sh` accepts any successful HTTP answer. Probing `/.well-known/t3/environment` would prove it's
    T3 that answered. A comment in `sandbox/t3-settings.sh` about how `t3 up` stores the LAN setting is out of
    date: 0.1.13 writes `T3CODE_LAN=false` to `service.env`.
  - T3 can publish itself over Tailscale Serve (`T3CODE_TAILSCALE_SERVE=true`, `T3CODE_TAILSCALE_SERVE_PORT=443` in
    its service environment), which could replace `sandbox/serve-t3.sh`. Keep the `/desktop` cleanup and the
    readiness check. First test a cold boot, a T3 restart and a tailscaled restart in a throwaway sandbox, since
    T3 logs a failed publish and keeps serving locally.
  - T3's Settings → Providers already shows Claude, Codex and Antigravity sign-in status, so doctor's copy could
    go. Keep the OpenCode Go key check: T3's OpenCode probe doesn't prove the key exists.
