# t3-sandbox

An isolated Ubuntu machine on your Linux host where a T3 Code server and its agents work with full root, so they never
stop to ask. It's an unprivileged [Incus](https://linuxcontainers.org/incus/) system container: root inside maps to
an unused ID range on the host, so your files on the host stay out of reach. It shows up on your tailnet as its own
device, and you link it in T3 like any other environment.

## Set up a fresh host

Needs an Arch, Debian 13+, Ubuntu 26.04+, Fedora 45+ or NixOS host with Tailscale, `gh` logged in, a Git identity,
and this repo cloned. The tailnet needs MagicDNS and HTTPS certificates turned on (admin console → DNS), because T3
links only over HTTPS.

The sandbox's disk is btrfs either way, for snapshots that cost only what changed after them. If the host's
`/var/lib` is on btrfs, the sandbox shares that filesystem with no fixed size. Otherwise it lives in a file that
grows as used, up to `POOL_SIZE` (100 GiB unless you pass `POOL_SIZE=…` to the first `make up`). On NixOS the
module's `poolSize` decides instead: a 100 GiB file by default, or `null` for a btrfs `/var/lib`.

On NixOS, first add the flake's module to your system config and rebuild; `make up` then skips host setup:

```nix
# flake.nix inputs
t3-sandbox.url = "git+ssh://git@github.com/abdulrahman-aj/t3-sandbox";
# NixOS modules
t3-sandbox.nixosModules.default
{ t3-sandbox = { enable = true; user = "you"; }; } # poolSize = null to use a btrfs /var/lib directly
```

The module turns on nftables, which Incus on NixOS requires. Get `make` from the repo's dev shell: `nix develop`.

Run `make up` in a terminal. It takes about 15 minutes and stops only for what needs you:

1. Your sudo password, to install Incus. On Arch that's a full `pacman -Syu`; if it brings a new kernel, reboot and
   run `make up` again, since Incus can't start until then.
2. A Tailscale login link for the sandbox's own device.
3. Claude and Codex sign-ins. Each machine gets its own login, because subscription refresh tokens rotate and a
   shared copy would sign one machine out. The OpenCode Go key is copied from this host if it has one.
4. Linking: it ends by printing the sandbox's HTTPS address and a one-time pairing code. Paste both into T3 on your
   laptop.
5. Antigravity: in T3, open the sandbox's Settings → Providers → Antigravity → Sign in. T3 gives `agy` a private
   profile, so a terminal sign-in doesn't count.

The sandbox is named after the host, such as `myhost-sandbox`, and so is its tailnet device and HTTPS address
(`https://myhost-sandbox.<tailnet>.ts.net`) when that name is free on the tailnet. To choose another, pass
`NAME=…` to every target. Every step is idempotent: re-running `make up` needs no sudo once Incus is set up,
re-provisions the sandbox, refreshes its GitHub token, puts T3's remote access back to the settings above, and
asks only for sign-ins that are missing. That fixes most of what `make doctor` flags. `make pair` prints a fresh
code at any time. After the first `make up`, log out and
back in before using the other targets, so your shell picks up the `incus-admin` group.

## Day to day

| Command | Does |
| --- | --- |
| `make shell` | Shell as the `agent` user |
| `make doctor` | Check that the sandbox and T3 work, the sandbox updated in the last two days and every agent is signed in, with a fix for each failure |
| `make update` | Update now instead of waiting for tonight, then run `make doctor`. Run `make snapshot` first for a fresh rollback point |
| `make snapshot SNAP=name` | Snapshot before something risky (`SNAP` is optional) |
| `make restore` | List snapshots, including the daily ones |
| `make restore SNAP=name` | Roll the whole sandbox back |
| `make destroy` | Delete the sandbox and its snapshots, logging its tailnet device out first |
| `make uninstall` | Destroy the sandbox, then remove Incus and its data from the host |

The sandbox updates itself every night at about 4:00 in the host's timezone: Ubuntu packages, mise and the agent
CLIs, and T3. If the host was off then, the update runs shortly after it boots. T3 restarts only when it got a new
version; a thread caught mid-command loses that command, and T3 resumes the thread so the agent runs it again (a
command that was half done may be repeated). Docker containers usually keep running through Docker's own updates,
thanks to Docker's live-restore, which provisioning turns on unless `/etc/docker/daemon.json` already exists.
`make doctor` reports a sandbox that hasn't updated in two days.

While the sandbox is running, Incus takes a snapshot every day at 3:00, an hour before the update. Every snapshot,
including the ones you take, is deleted after two weeks. On btrfs, snapshots are
copy-on-write and cheap.

## What's inside

Ubuntu 26.04 rather than NixOS, because agents with root expect `apt install` and prebuilt binaries to work. Nix is
installed too, so project flakes work. Also: Docker, `gh`, Tailscale, and mise with node, claude, codex, agy and
opencode. Your [agent-config](https://github.com/abdulrahman-aj/agent-config) is deployed with its own `make install`.
T3's headless browser covers browser tasks.

Memory is capped at 16 GiB but not reserved: the container uses only what its processes use. Deferred decisions
are in [TODO.md](TODO.md).
