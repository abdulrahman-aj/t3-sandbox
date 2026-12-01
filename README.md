# t3-sandbox

An isolated Ubuntu machine on your Linux host where a T3 Code server and its agents work with full root, so they never
stop to ask. It's an unprivileged [Incus](https://linuxcontainers.org/incus/) system container: root inside maps to
an unused ID range on the host, so your files on the host stay out of reach. Its network reaches the internet but
not the host or your LAN. It shows up on your tailnet as its own device, where tailnet policy decides what it can
reach, and you link it in T3 like any other environment.

## Install

Runs on Arch, Debian 13+, Ubuntu 26.04+, Fedora 45+ and NixOS. Packages come from signed repos, so your system's
updates keep `t3-sandbox` current. The sandbox updates itself.
The signing key's fingerprint is `AA04A3F0011865CE282DDA47C274B759F6281702`.

**Debian and Ubuntu:**

```sh
sudo curl -fsSLo /etc/apt/keyrings/t3-sandbox.asc https://abdulrahman-aj.github.io/t3-sandbox/key.asc
echo 'deb [signed-by=/etc/apt/keyrings/t3-sandbox.asc] https://abdulrahman-aj.github.io/t3-sandbox/deb ./' |
  sudo tee /etc/apt/sources.list.d/t3-sandbox.list
sudo apt update && sudo apt install t3-sandbox
```

**Fedora:** dnf asks you to accept the signing key on first install.

```sh
sudo curl -fsSLo /etc/yum.repos.d/t3-sandbox.repo https://abdulrahman-aj.github.io/t3-sandbox/rpm/t3-sandbox.repo
sudo dnf install t3-sandbox
```

**Arch:** the repo is served from GitHub Releases, not the AUR.

```sh
curl -fsSL https://abdulrahman-aj.github.io/t3-sandbox/key.asc | sudo pacman-key --add -
sudo pacman-key --lsign-key AA04A3F0011865CE282DDA47C274B759F6281702
printf '\n[t3-sandbox]\nServer = https://github.com/abdulrahman-aj/t3-sandbox/releases/latest/download\n' |
  sudo tee -a /etc/pacman.conf
sudo pacman -Syu t3-sandbox
```

**NixOS:** add the flake's module to your system config and rebuild. It sets up Incus and installs the
`t3-sandbox` command.

```nix
# flake.nix inputs
t3-sandbox.url = "github:abdulrahman-aj/t3-sandbox";
# NixOS modules
t3-sandbox.nixosModules.default
{ t3-sandbox = { enable = true; user = "you"; }; }
```

The module turns on nftables, which Incus on NixOS requires.

**From a checkout:** `make install` puts `t3-sandbox` in `~/.local/bin`. It needs Incus's dependencies, which
`t3-sandbox up` installs, plus `gh`, `git` and `curl`.

Each install includes tab completion for bash, fish and zsh. Bash needs the `bash-completion` package, which
Arch leaves optional. After `make install`, zsh needs `fpath+=(~/.local/share/zsh/site-functions)` before
`compinit`.

## Set up

Needs Tailscale, `gh` logged in and a Git identity on the host. The tailnet needs MagicDNS and HTTPS certificates
turned on (admin console → DNS), because T3 links only over HTTPS.

Run `t3-sandbox up` in a terminal. It takes about 15 minutes and stops only for what needs you:

1. Your sudo password, to install Incus. On Arch that's a full `pacman -Syu`; if it brings a new kernel, reboot and
   run `t3-sandbox up` again, since Incus can't start until then.
2. A Tailscale login link for the sandbox's own device.
3. Claude and Codex sign-ins. Each machine gets its own login, because subscription refresh tokens rotate and a
   shared copy would sign one machine out. The OpenCode Go key is copied from this host if it has one.
4. Linking: it ends by printing the sandbox's HTTPS address and a one-time pairing code. Paste both into T3 on your
   laptop.
5. Antigravity: in T3, open the sandbox's Settings → Providers → Antigravity → Sign in. T3 gives `agy` a private
   profile, so a terminal sign-in doesn't count.

Every step is idempotent: re-running `t3-sandbox up` needs no sudo once Incus is set up, re-provisions the sandbox,
refreshes its GitHub token, puts T3's remote access back to the settings above, and asks only for sign-ins that are
missing. That fixes most of what `t3-sandbox doctor` flags. After the first run, log out and back in so your shell
picks up the `incus-admin` group.

### Settings

Read by every command from `~/.config/t3-sandbox/config`, one `NAME=value` per line (`#` starts a comment
line), so they apply whichever shell you use. An environment variable of the same name overrides the file, even
when empty: `T3_SANDBOX_AGENT_CONFIG= t3-sandbox up` skips the agent config once.

```sh
T3_SANDBOX_AGENT_CONFIG=you/agent-config
```


| Variable | Default | Does |
| --- | --- | --- |
| `T3_SANDBOX_NAME` | `<host>-sandbox` | The sandbox's name, which is also its tailnet device and HTTPS address (`https://<name>.<tailnet>.ts.net`) |
| `T3_SANDBOX_AGENT_CONFIG` | unset | A GitHub repo (`owner/name`, may be private; other hosts aren't supported) cloned into the sandbox, whose `make install` deploys your agent instructions and skills |
| `T3_SANDBOX_POOL_SIZE` | `100GiB` | Storage limit on hosts without a btrfs `/var/lib`; read by the first `up` |
| `T3_SANDBOX_IMAGE` | `images:ubuntu/26.04` | The sandbox's image |

The sandbox's disk is btrfs either way, for snapshots that cost only what changed after them. If the host's
`/var/lib` is on btrfs, the sandbox shares that filesystem with no fixed size. Otherwise it lives in a file that
grows as used, up to `T3_SANDBOX_POOL_SIZE`. On NixOS the module's `poolSize` decides instead: a 100 GiB file by
default, or `null` for a btrfs `/var/lib`.

## Day to day

| Command | Does |
| --- | --- |
| `t3-sandbox shell` | Shell as the `agent` user |
| `t3-sandbox doctor` | Check that the sandbox and T3 work, the sandbox updated in the last two days and every agent is signed in, with a fix for each failure |
| `t3-sandbox pair` | Print a fresh pairing code |
| `t3-sandbox update` | Update now instead of waiting for tonight, then run `doctor`. Take a snapshot first for a fresh rollback point |
| `t3-sandbox snapshot [name]` | Snapshot before something risky |
| `t3-sandbox restore` | List snapshots, including the daily ones |
| `t3-sandbox restore name` | Roll the whole sandbox back |
| `t3-sandbox destroy` | Delete the sandbox and its snapshots, logging its tailnet device out first |
| `t3-sandbox uninstall` | Destroy the sandbox, then remove Incus and its data from the host |

The sandbox updates itself every night at about 4:00 in the host's timezone: Ubuntu packages, mise and the agent
CLIs, and T3. If the host was off then, the update runs shortly after it boots. T3 restarts only when it got a new
version; a thread caught mid-command loses that command, and T3 resumes the thread so the agent runs it again (a
command that was half done may be repeated). Docker containers usually keep running through Docker's own updates,
thanks to Docker's live-restore, which provisioning turns on unless `/etc/docker/daemon.json` already exists.
`t3-sandbox doctor` reports a sandbox that hasn't updated in two days.

While the sandbox is running, Incus takes a snapshot every day at 3:00, an hour before the update. Every snapshot,
including the ones you take, is deleted after two weeks. On btrfs, snapshots are copy-on-write and cheap.

## What's inside

Ubuntu 26.04 rather than NixOS, because agents with root expect `apt install` and prebuilt binaries to work. Nix is
installed too, so project flakes work. Also: Docker, `gh`, Tailscale, and mise with node, claude, codex, agy and
opencode. T3's headless browser covers browser tasks.

The sandbox has its own Incus bridge, `t3-sandbox`, with a network ACL that rejects connections to private
addresses: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, link-local 169.254.0.0/16 and 100.64.0.0/10, where tailnet
addresses live. So the sandbox can't reach the host's services or other machines on your LAN, and port isolation
keeps sandboxes with different `T3_SANDBOX_NAME`s on one host apart. The internet works, and so do the bridge's
DHCP and DNS and Docker containers inside the sandbox. Tailnet traffic goes through the sandbox's own Tailscale,
which the ACL doesn't see, so tailnet policy decides what it reaches there. On hosts set up before the ACL existed,
the next `t3-sandbox up` moves the sandbox to the bridge, which changes its local IP address once.

Three gaps remain. A host with a public address on one of its own interfaces is reachable there. Incus lets DNS
and DHCP from the bridge through ahead of the ACL, to ports 53 and 67 on any of the host's addresses, so a DNS or
DHCP server the host runs is reachable. And the ACL relies on Incus's nftables firewall, which Incus picks unless
the host has legacy iptables rules and no nftables ones (`incus info | grep firewall` shows which). With the
iptables one, the host's Tailscale may accept the sandbox's traffic to tailnet addresses before the ACL rejects it.

Tailscale on the sandbox finds its peers through the internet. Your laptop, when it's on the same LAN as the host,
can't connect to the sandbox through a LAN address, so it connects directly only if your router supports hairpin
NAT. Otherwise the connection goes through a relay: a Tailscale peer relay if your tailnet has one the sandbox can
reach, or else DERP, which adds latency. Away from that LAN, the ACL doesn't change how Tailscale connects.
`tailscale ping <sandbox name>` on the laptop shows which path it takes.

Memory is capped at 16 GiB but not reserved: the container uses only what its processes use. Deferred decisions
are in [TODO.md](TODO.md).

## Working on this repo

`make check` lints the scripts, `make packages` builds the .deb, .rpm and Arch package, and
`make test-host DISTRO=images:debian/13` installs that distro's package in a throwaway VM and tests host setup
(needs Incus and about 8 GiB of free RAM). CI runs it for every distro on each PR.

To release: bump `version` in `bin/t3-sandbox` in a PR, merge it, then tag that main commit `v<version>` and push
the tag. The Packages workflow builds and waits for `abdulrahman-aj-release` to approve the `release` environment;
only then does it sign, publish the GitHub Release and the pacman repo, and deploy the apt and dnf repos to Pages.
The Repos workflow then installs it from the published repos on each distro (`make test-repos` does the same locally).
Tags can't be moved or deleted; fix a bad release with a new version.
