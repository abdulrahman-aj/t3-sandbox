# t3-sandbox

An isolated Ubuntu machine on your Linux host where a T3 Code server and its agents work with full root, so they never
stop to ask. It's an unprivileged [Incus](https://linuxcontainers.org/incus/) system container: root inside maps to
an unused ID range on the host, so your files on the host stay out of reach. It shows up on your tailnet as its own
device, and you link it in T3 like any other environment.

## Set up a fresh host

Needs an Arch host with a btrfs root, Tailscale, `gh` logged in, a Git identity, and this repo cloned. The tailnet
needs MagicDNS and HTTPS certificates turned on (admin console → DNS), because T3 links only over HTTPS.

```sh
make host-setup   # installs Incus (full pacman -Syu), storage, network; asks for sudo
```

If the upgrade installed a new kernel, reboot and run `make host-setup` again, since Incus can't start until then.
Once it succeeds, log in again so your user picks up the `incus-admin` group.

```sh
make create       # creates the sandbox and installs tools; re-run to re-provision
make connect      # Tailscale login URL, GitHub token, agent-config, T3 service
```

Then sign in to the providers once, inside the sandbox (`make shell`): `claude`, `codex login --device-auth`,
`opencode auth login`. Antigravity signs in from T3's provider settings. Logins made here are separate from other
machines, so refresh tokens aren't shared between them.

Link the sandbox from T3 on your laptop at its HTTPS address, which
`incus exec t3-sandbox -- tailscale serve status` prints (`https://t3-sandbox.<tailnet>.ts.net`). Get a one-time
pairing code from `t3 pair --ttl 15m` inside the sandbox.

## Day to day

| Command | Does |
| --- | --- |
| `make shell` | Shell as the `agent` user |
| `make snapshot SNAP=name` | Snapshot before something risky |
| `make snapshots` | List snapshots, including the daily ones |
| `make restore SNAP=name` | Roll the whole sandbox back |
| `make destroy` | Delete the sandbox and its snapshots |

While the sandbox is running, Incus takes a snapshot every day and keeps it for two weeks. On btrfs, snapshots are
copy-on-write and cheap.

## What's inside

Ubuntu 26.04 rather than NixOS, because agents with root expect `apt install` and prebuilt binaries to work. Nix is
installed too, so project flakes work. Also: Docker, `gh`, Tailscale, and mise with node, claude, codex, agy and
opencode. Your [agent-config](https://github.com/abdulrahman-aj/agent-config) is deployed with its own `make install`.
T3's headless browser covers browser tasks.

Memory is capped at 16 GiB but not reserved: the container uses only what its processes use. Deferred decisions
are in [TODO.md](TODO.md).
