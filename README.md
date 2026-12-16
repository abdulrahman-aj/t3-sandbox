# t3-sandbox

An isolated Ubuntu machine on your Linux host where a T3 Code server and its agents work with full root, so they never
stop to ask. It's an unprivileged [Incus](https://linuxcontainers.org/incus/) system container: root inside maps to
an unused ID range on the host, so your files on the host stay out of reach. Its network reaches the internet but
not the host or your LAN. It shows up on your tailnet as its own device, where tailnet policy decides what it can
reach. A Linux machine running T3 can link it automatically.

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

**Windows 11:** in PowerShell, run

```powershell
irm https://abdulrahman-aj.github.io/t3-sandbox/install.ps1 | iex
```

It needs at least 16 GiB of RAM and virtualization turned on in the firmware. It asks for one Windows (UAC)
approval and sets up WSL, a Debian distro named `t3-sandbox` that runs the Debian package, a task that starts the
sandbox at boot before anyone logs in, a [tray icon](#tray-icon) and a `t3-sandbox` command for PowerShell. On a PC that never ran WSL,
turning on Virtual Machine Platform needs one restart, after which setup continues by itself when you log back in.
It then copies your Git identity and GitHub login from Windows, or asks for them, and runs `t3-sandbox up`. The
sandbox is separate from one on the PC's Linux boot, and is named `<computer>-win-sandbox`. Running the command
again repairs and updates the Windows side; `t3-sandbox uninstall-windows` removes it. Details, and what's still
untested, are in [docs/windows.md](docs/windows.md).

**From a checkout:** `make install` puts `t3-sandbox` and `heavy` in `~/.local/bin`. It needs Incus's dependencies,
which `t3-sandbox up` installs, plus `gh`, `git`, `curl`, `jq` and the OpenSSH client. `heavy` needs Python 3 and
rsync. With this per-user install, set `AGENT_HEAVY_JOBS=deny` yourself to route jobs. `make install` starts the
link timer when the installing user has a running systemd user manager. It doesn't install the system service
that keeps the host [awake](#staying-awake).

Each install includes tab completion for bash, fish and zsh. Bash needs the `bash-completion` package, which
Arch leaves optional. After `make install`, zsh needs `fpath+=(~/.local/share/zsh/site-functions)` before
`compinit`.

## Set up

Needs KVM (hardware virtualization turned on, so `/dev/kvm` exists), Tailscale, `gh` logged in and a Git identity
on the host. When the host runs Tailscale, sign it in as a login allowed to reach the sandbox by the tailnet
policy, usually YOUR_LOGIN in the policy guide. The tailnet needs MagicDNS and HTTPS certificates turned on
(admin console → DNS), because T3 links over HTTPS.

Run `t3-sandbox up` in a terminal. It takes about 15 minutes and stops only for what needs you:

1. On first creation, choose memory and CPU limits and whether to accept heavy jobs from your other machines for
   any settings you left unset. Press Enter to use the displayed default. The Windows installer uses
   `up --no-prompt` to skip these questions.
2. Your sudo password, to install Incus. On Arch that's a full `pacman -Syu`; if it brings a new kernel, reboot and
   run `t3-sandbox up` again, since Incus can't start until then.
3. A Tailscale login link for the sandbox's own device, tagged `tag:t3-sandbox` so it can't reach your other
   devices. Until your tailnet policy allows the tag and lets your devices reach the sandbox's HTTPS address,
   `up` stops and prints the change to make ([host/tailnet-policy.md](host/tailnet-policy.md)); make it, then run
   `up` again. `up` checks that address from this host, so on a host that isn't on the tailnet it only says it
   couldn't check. A sandbox that joined before the tag asks for this login once more.

It ends by printing a pairing link. Add it under Settings → Environments in your T3 app to connect directly
for its settings pages. Then sign the agents in from T3, as the lines above the link remind you:

- Antigravity: open the sandbox's Settings → Providers in T3 and click Sign in.
- Claude, Codex and OpenCode Go: open a thread on the sandbox in T3 and press Ctrl+J for a terminal, which runs in
  the sandbox. There, run `claude auth login`, `codex login --device-auth` and
  `opencode auth login 'OpenCode Go'`. T3's settings offer Codex only through "Continue with ChatGPT", which swaps
  the sandbox's Codex for one T3 downloads and manages.

### Automatic linking for agents

Install t3-sandbox on each Linux machine whose T3 agents should be able to start threads in the sandboxes.
Turn on Settings → Labs → Linked environments once on each machine. `up` turns it on inside the sandbox.
Keep T3's data directory at the default `~/.t3` on these machines. A custom `--base-dir` or `T3CODE_HOME`
puts that server outside the timer's scope.

The packaged `t3-sandbox-link.timer` starts the next time you log in. Every five minutes it checks for online
sandboxes on the tailnet and uses Tailscale SSH to pair any missing links with full access. A sandbox you unlink
by hand is linked again on the next run if it's still online and tagged. Take it off the tailnet or destroy it
to stop linking it. Windows runs the sandbox in WSL, and the link timer is for Linux machines running their own
T3 server.

### Linking sandboxes to each other

When the tailnet policy allows sandboxes to reach each other's T3 on 443, the same timer links them to each other.
An agent in one sandbox can then start threads in another. Run `t3-sandbox up` with 0.4.0 or later on every host
first, so the desktop is off 443, then add the mesh block from [the policy guide](host/tailnet-policy.md#optional-mesh-policy).

For T3's settings pages, pair your app directly with each sandbox once. Add the link from `t3-sandbox up` or
`t3-sandbox pair` under Settings → Environments. With the "All environments" scope, an edit reaches every
directly paired sandbox, and a setting that differs between them shows as Mixed. To find those, ask an agent
on your own machine, as `pair` suggests:

> Compare my T3 settings with the linked environment NAME, and list the settings that differ, with the Settings
> page for each.

Use the sandbox's name in place of NAME. Then pick values for those rows with "All environments" selected.

Each machine gets its own Claude and Codex login, because subscription refresh tokens rotate and a shared copy
would sign one machine out. The OpenCode Go key is a fixed API key, so `up` copies this host's into the sandbox if
this host has one.

Every step is idempotent: re-running `t3-sandbox up` needs no sudo once Incus is set up, re-provisions the sandbox,
refreshes its GitHub token, and puts T3's remote access back to the settings above. That fixes most of what
`t3-sandbox doctor` flags. After the first run, log out and back in so your shell picks up the `incus-admin` group.

### Settings

Read by every command from `~/.config/t3-sandbox/config`, one `NAME=value` per line (`#` starts a comment
line), so they apply whichever shell you use. An environment variable of the same name overrides the file, even
when empty: `T3_SANDBOX_AGENT_CONFIG= t3-sandbox up` skips the agent config, and pauses its nightly refresh until
the next `up` with it set.

```sh
T3_SANDBOX_AGENT_CONFIG=you/agent-config
```


| Variable | Default | Does |
| --- | --- | --- |
| `T3_SANDBOX_NAME` | `<host>-sandbox` | The sandbox's name, which is also its tailnet device and HTTPS address (`https://<name>.<tailnet>.ts.net`) |
| `T3_SANDBOX_AGENT_CONFIG` | unset | A GitHub repo (`owner/name`, may be private; other hosts aren't supported) cloned into the sandbox, whose `make install` deploys your agent instructions and skills |
| `T3_SANDBOX_POOL_SIZE` | `100GiB` | The most host disk the sandbox and its snapshots can take; read by the first `up` and by `migrate-storage` |
| `T3_SANDBOX_IMAGE` | `images:ubuntu/26.04` | The sandbox's image |
| `T3_SANDBOX_MEMORY` | `16GiB`, or three quarters of the host's RAM if less | The sandbox's memory limit (see [Limits](#limits)) |
| `T3_SANDBOX_CPUS` | `all` | How many of the host's CPUs the sandbox may use |
| `T3_SANDBOX_CPU_PRIORITY` | `low` | `low` lets the host's own programs take the CPU first; `normal` shares it evenly |
| `T3_SANDBOX_STAY_AWAKE` | `1` | `0` lets the host sleep when idle while the sandbox runs (see [Staying awake](#staying-awake)) |
| `T3_SANDBOX_WORKER` | `no` without a prompt | `yes` opts in to heavy jobs from your other machines (see [Heavy jobs](#heavy-jobs)) |
| `T3_SANDBOX_AGENTS` | `claude,codex,agy,opencode` | The agent CLIs that `up` installs and `doctor` reports on. `up` removes the ones you leave out and turns their T3 providers off, and turns on the providers of the ones you list, OpenCode's and Antigravity's included, which T3 leaves off |

`T3_SANDBOX_VMS` is gone: every sandbox gets KVM now (see [VMs in the sandbox](#vms-in-the-sandbox)). A config that
still sets it gets a notice to delete the line.

`T3_SANDBOX_AGENT_CONFIG` is kept current. Every `up` and the nightly update fetch the clone, fast-forward its
default branch, run `make install` again and re-link the sandbox's skills. A clone with uncommitted changes to
tracked files, commits of its own or another branch checked out is left as it is, and a clone of another repo
than the setting's is never installed. That and any failure, a failed clone included, show in `t3-sandbox doctor`
as `info`, never as a failure, so `up` still finishes; a failed install is retried on the next run. `up` with an empty
`T3_SANDBOX_AGENT_CONFIG` turns the nightly refresh off until an `up` sets it again.

The sandbox's disk is btrfs, for snapshots that cost only what changed after them. It lives in a file under
`/var/lib/incus/disks` that grows as the sandbox writes, up to `T3_SANDBOX_POOL_SIZE` with snapshots included, on
any host filesystem. An agent that fills it gets "no space left" errors inside the sandbox, and the host keeps the
rest of its disk. Space the sandbox frees goes back to the host unless a snapshot still holds it. Snapshots of the
host's own filesystem are outside this limit: one that includes `/var/lib/incus` keeps old copies of the file. To
raise the limit later, run `incus storage set default size=200GiB`; it can't shrink. On NixOS the module's
`poolSize` decides instead: a 100 GiB file by default, or `null` to put the storage straight on a btrfs `/var/lib`
with no limit.

### Capping an older sandbox

On a btrfs `/var/lib`, version 0.1.2 and older put the storage straight on the host's filesystem with no limit.
`t3-sandbox migrate-storage` moves the sandbox and its snapshots into a `T3_SANDBOX_POOL_SIZE` file. The sandbox
is stopped while its data is copied out to a temporary pool and back, since Incus can't rename the pool. The
command refuses to start if the host has less free space than the limit. If the sandbox turns out to take more
than 80% of the limit, it moves it back unchanged and says so. Re-running it after a failure picks up where it
stopped.

## Day to day

| Command | Does |
| --- | --- |
| `t3-sandbox shell` | Shell as the `agent` user |
| `t3-sandbox doctor` | Check that the sandbox and T3 work, the sandbox is tagged and opens no SSH or HTTPS connection to your other tailnet devices (a smoke check), that it updated in the last two days and that each agent is still told it's in the sandbox (the note and the `t3-sandbox` skill, which your agent-config can undo), with a fix for each failure. It also says which agents are signed in, as T3 last saw (OpenCode Go: whether its key is there), and whether t3-sandbox has an update, neither of which counts as a failure |
| `t3-sandbox pair` | Print a fresh pairing link |
| `t3-sandbox tray` | Show the [tray icon](#tray-icon), which your desktop starts at login |
| `t3-sandbox desktop` | Start the sandbox's desktop and print its address (see [Desktop](#desktop)) |
| `t3-sandbox desktop stop` | Stop the desktop |
| `t3-sandbox update` | Update now instead of waiting for tonight, then run `doctor`. Take a snapshot first for a fresh rollback point |
| `t3-sandbox snapshot [name]` | Snapshot before something risky |
| `t3-sandbox restore` | List snapshots, including the daily ones |
| `t3-sandbox restore name` | Roll the whole sandbox back |
| `t3-sandbox limits` | Show the memory, CPU and priority limits and what the sandbox uses now, or change them (see [Limits](#limits)) |
| `t3-sandbox worker [yes|no|reset]` | Show or change whether the sandbox accepts heavy jobs (see [Heavy jobs](#heavy-jobs)) |
| `t3-sandbox destroy` | Delete the sandbox and its snapshots, logging its tailnet device out first |
| `t3-sandbox uninstall` | Destroy the sandbox, then remove Incus and its data from the host |

The sandbox updates itself every night at about 4:00 in the host's timezone: Ubuntu packages, mise and the agent
CLIs, and T3. If the host was off then, the update runs shortly after it boots. T3 restarts only when it got a new
version; a thread caught mid-command loses that command, and T3 resumes the thread so the agent runs it again (a
command that was half done may be repeated). Docker containers usually keep running through Docker's own updates,
thanks to Docker's live-restore, which provisioning turns on unless `/etc/docker/daemon.json` already exists.
`t3-sandbox doctor` reports a sandbox that hasn't updated in two days.

While the sandbox is running, Incus takes a snapshot every day at 3:00, an hour before the update. Every snapshot,
including the ones you take, is deleted after two weeks. Snapshots are copy-on-write: each holds only what changed
since, and that counts toward the storage limit. A full sandbox can't be snapshotted, because Incus writes each
snapshot's config into the sandbox's disk. If it runs out of space, `t3-sandbox restore` lists the snapshots and
`incus snapshot delete <sandbox> <snapshot>` frees what one holds.

### Tray icon

On a desktop, a tray icon shows whether the sandbox runs, whether t3-sandbox has an update and whether
`t3-sandbox doctor` found a problem. An update is a newer release on GitHub, which it checks for every 6 hours, or
an installed version that `t3-sandbox up` hasn't applied yet; `up` records the version it applied on the sandbox
when it succeeds. Doctor runs in the background every 6 hours, 30 minutes after a failure, and after the sandbox
starts, stops or changes version. The icon is a "T3" tile with a badge: green while the sandbox runs, blue for
an update and red for a problem. While the sandbox is stopped, the tile is grey, with no badge. The menu:

- **Open T3** opens the sandbox's HTTPS address, or says why it can't, such as Tailscale being off on this computer.
- **Update**, shown only when there is one, opens a terminal. On Linux it runs the distro's full upgrade
  (`sudo apt update && sudo apt upgrade`, `sudo dnf upgrade` or `sudo pacman -Syu`), then `t3-sandbox up`; if the
  upgrade brought a new kernel, it asks you to reboot first instead. On Windows it reruns the install command,
  which asks for no Windows approval when only the package changed. When only `up` is pending, it runs just that.
- **Doctor** runs `t3-sandbox doctor` in a terminal.
- **Pair a device** copies a fresh pairing link to the clipboard.

On Linux, the icon is a StatusNotifierItem, which KDE Plasma, Cinnamon, XFCE, MATE, Budgie, COSMIC and Ubuntu's
GNOME show; plain GNOME needs the AppIndicator extension. It needs PyGObject, which the package only suggests so
that servers don't get it: install `python3-gi` (Debian, Ubuntu), `python3-gobject-base` (Fedora) or
`python-gobject` (Arch) if your desktop lacks it. Copying uses `wl-copy`, KDE's Klipper, `xclip` or `xsel`,
whichever works first. The desktop starts it at login from `/etc/xdg/autostart/t3-sandbox-tray.desktop`, and
`t3-sandbox tray` starts it now. To turn it off, copy that file to `~/.config/autostart/` and add `Hidden=true`.
On Windows, setup starts it at each logon. Windows 11 would hide the icon under the taskbar's ^ menu, so the tray
moves it onto the taskbar the first time it shows. If you hide it again, it stays hidden. NixOS has no tray yet.

Without a tray, `t3-sandbox doctor` prints the same updates as `info` lines, and the package says to run
`t3-sandbox up` after each upgrade.

When upgrading to automatic linking, apply the [base tailnet policy](host/tailnet-policy.md) again and rerun
`t3-sandbox up` on each sandbox host. Replace the old `autogroup:member` rule for port 443 in `grants` or `acls`
and keep any existing mesh grant and its tests. Remove `T3_SANDBOX_SSH` and `T3_SANDBOX_MESH` from host settings.

### Staying awake

A host that sleeps takes the sandbox off the tailnet until someone wakes it. So while the sandbox runs, a system
service holds a logind idle inhibitor, which stops the host from sleeping when idle. You can still put it to sleep
from the menu, the lid or the power button, and your power settings stay as they are. `systemd-inhibit --list`
shows the inhibitor with `t3-sandbox` as its owner. The service checks every 30 seconds, so the inhibitor appears
within 30 seconds of the sandbox starting. It goes away as quickly when the sandbox stops, when `destroy` deletes it
and when `uninstall` removes the package. After a reboot, the sandbox starts by itself and the inhibitor comes back
with it.

Set `T3_SANDBOX_STAY_AWAKE=0` and run `t3-sandbox up` to let the host sleep when idle. The package installs and
enables the service, `t3-sandbox-stay-awake`; on NixOS the module does. The service runs as root, so logind allows
the inhibitor without polkit or a login session. `t3-sandbox doctor` checks that the inhibitor is there.

logind's own `IdleAction` honors the inhibitor. A desktop that suspends on its own idle timer honors it only if
it checks logind's inhibitors first, and not every desktop does. If the host still sleeps, turn off your desktop's
automatic suspend.

On Windows, the start-at-boot task keeps the PC awake instead, with the same effect on idle and manual sleep, and
shows in `powercfg /requests`. It reads `T3_SANDBOX_STAY_AWAKE` from the distro's config every minute, so a change
needs no `up`. After Windows wakes from a sleep longer than about 5 seconds, the task makes its keep-awake request
again, because on the test machine Windows ignored one made before the sleep. It also restarts Tailscale in the
sandbox then, since Tailscale there couldn't reach Tailscale's servers after Windows slept.

### Limits

`t3-sandbox limits` changes how much of the host the sandbox may use while it runs, such as before you start a
game. Nothing restarts, and the change stays through restarts and reboots.

```sh
t3-sandbox limits memory=8GiB cpus=4   # change
t3-sandbox limits reset                # back to your settings
t3-sandbox limits                      # show limits and current use
```

| Key | Values | Default |
| --- | --- | --- |
| `memory` | A size such as `8GiB` or `512MiB` | `16GiB`, or three quarters of the host's RAM if less |
| `cpus` | A number up to the host's CPU count, or `all` | `all` |
| `priority` | `low` or `normal` | `low` |

Each limit comes from the first of these that sets it:

1. An answer you type at the first `up` or a change from `t3-sandbox limits KEY=VALUE`. Incus stores the override
   on that sandbox, so later runs keep it and other sandboxes sharing your config file use their own limits.
   `t3-sandbox limits reset` removes overrides. Setting a key to its configured value with `t3-sandbox limits`
   removes that key's override.
2. The settings `T3_SANDBOX_MEMORY`, `T3_SANDBOX_CPUS` and `T3_SANDBOX_CPU_PRIORITY`. `up` and every change with
   `t3-sandbox limits` apply them, so after you edit the config file, `t3-sandbox limits reset` applies it without
   a full `up`.
3. The defaults above.

`t3-sandbox limits` and `t3-sandbox doctor` print each limit in effect, its setting and the sandbox's use. A `*`
marks an override, and a `!` marks a setting that changed since it was applied.

The memory limit is a ceiling, not a reservation: memory the sandbox doesn't use stays with the host. The default
never exceeds three quarters of the host's RAM, rounded down to a whole GiB (or a MiB below 1 GiB), so a job that
runs away is killed inside the sandbox while the host keeps a quarter for itself; on a 14 GiB laptop that's 10 GiB.
A limit you set above the host's RAM still applies as set, since swap or zram can make room for it. A limit below
the sandbox's use makes the kernel drop the sandbox's file cache. Below what its processes hold, the kernel
would kill processes in the sandbox, maybe T3 or an agent, until the rest fits. So `t3-sandbox limits` refuses
such a limit and says how much the sandbox needs; stop some work in the sandbox first or pick a bigger value. The
rest of that command doesn't apply either, as with any refused argument. To take load off the host while the
sandbox holds its memory, lower `cpus` on its own, which applies at once and kills nothing.

`cpus=4` pins the sandbox to 4 of the host's CPUs, and `nproc` in the sandbox says 4, so builds size themselves
to it.

Low priority gives the sandbox's cgroup a CPU weight of 1 against the 100 that the host's own programs get,
like `nice 19` for the whole sandbox. When both want the CPU, the host gets about 99% of it. When the host is
idle, the sandbox gets all of it. The host test measures both on every distro. Incus's own `limits.cpu.priority`
can't do this: on cgroup v2 it lowers the weight only to 90. The sandbox uses `limits.cpu.allowance=1%`, which
sets the weight to 1.

On Windows, WSL's VM has its own memory ceiling in `.wslconfig`, which setup sets to the larger of half the RAM
and the RAM minus 8 GiB. CPU priority ranks processes only inside WSL's VM, so for a game, lower `cpus` instead.

### Heavy jobs

Run `heavy -- make check` in a Git worktree to send the job from a laptop to a worker sandbox. The Linux packages
install `heavy` on the host, and `t3-sandbox up` installs it inside the sandbox. A worker runs jobs locally.
Other sandboxes refuse them.

On the host, `heavy` runs locally unless `AGENT_HEAVY_JOBS=deny`. With that setting, it looks for online workers
with both `tag:t3-sandbox` and `tag:t3-sandbox-worker`. It copies the worktree over SSH, including uncommitted
changes but skipping untracked files Git ignores. Use `heavy --out build -- make` to copy results back from
`build/`. See `heavy --help` for staging, cleanup and exit codes.

If no worker can start the job, `heavy` exits 255. With explicit permission, use `heavy --allow-local -- make check`
to allow local fallback if no worker is available. Once a job starts remotely, `heavy` never retries it locally.

The packages set `AGENT_HEAVY_JOBS=deny` for systemd user services on portable hosts outside VMs and containers.
To override detection, put `HEAVY_JOBS=allow` or `HEAVY_JOBS=deny` in
`~/.config/environment.d/70-heavy.conf`. Remove the override or use `HEAVY_JOBS=auto` to restore detection.
Run `systemctl --user daemon-reload` and restart T3 to pick up the change.

If you used `heavy` from agent-config, the policy check moved from install time to user manager startup and
reload. It now uses the same chassis check as `t3-sandbox up`, which consults DMI for any chassis type it
doesn't recognize. The package leaves the old `61-agent-heavy-jobs.conf` alone. Remove it to let automatic
detection control the policy.

#### Accept jobs from other machines

When the first interactive `up` asks whether to accept heavy jobs from your other machines, the default
is No on portable hosts and Yes elsewhere. Without a terminal or with `up --no-prompt`, an unset
`T3_SANDBOX_WORKER` defaults to `no`.

Before opting in, add `"tag:t3-sandbox-worker": ["YOUR_LOGIN"]` to `tagOwners` in your
[tailnet policy](host/tailnet-policy.md). The sandbox keeps `tag:t3-sandbox`, so it uses the existing grants.

The first answer is saved on the sandbox and overrides the `T3_SANDBOX_WORKER` environment or config setting.
Use `t3-sandbox worker yes` or `t3-sandbox worker no` to change the override, or `t3-sandbox worker reset`
to use the setting again. Then run `t3-sandbox up`. When the tags change, it prints a Tailscale login link;
open it to apply them. If the tags still differ, edit the device's tags in the Tailscale admin console.
`t3-sandbox doctor` checks whether the device has the expected tags.

## What's inside

Ubuntu 26.04 rather than NixOS, because agents with root expect `apt install` and prebuilt binaries to work. Nix is
installed too, so project flakes work. Also: Docker with Compose, `gh`, Tailscale, mise with node, uv, yq and the
agent CLIs in `T3_SANDBOX_AGENTS`, and the command-line tools agents reach for, such as `file`, gawk,
sqlite3, strace, poppler-utils and Git LFS (the list is in `sandbox/provision.sh`). T3's headless browser covers
browser tasks, and the desktop covers other GUI apps.

The sandbox has its own Incus bridge, `t3-sandbox`, with a network ACL that rejects connections to private
addresses: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, link-local 169.254.0.0/16 and 100.64.0.0/10, where tailnet
addresses live. So the sandbox can't reach the host's services or other machines on your LAN, and port isolation
keeps sandboxes with different `T3_SANDBOX_NAME`s on one host apart. The internet works, and so do the bridge's
DHCP and DNS and Docker containers inside the sandbox. Tailnet traffic goes through the sandbox's own Tailscale,
which the ACL doesn't see, so tailnet policy decides what it reaches there. The `tag:t3-sandbox` tag takes the
sandbox out of the rules for your own devices, as [host/tailnet-policy.md](host/tailnet-policy.md) explains. On
hosts set up before the ACL existed, the next `t3-sandbox up` moves the sandbox to the bridge, which changes its
local IP address once.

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

Agents' `sudo apt install` never stops at a debconf question, Nix lets the agent use the binary caches that flakes
declare once it accepts the flake's config, and mise trusts project configs under the agent's home. Every way in
(`t3-sandbox shell`, `incus exec`, T3 and its agents) gets the same PATH, defined in `sandbox/path.sh`; `sudo`
keeps Ubuntu's own. The same file sets `T3_SANDBOX=1`, so scripts and tools can tell they run in a sandbox.

Agents are told where they are. [sandbox/AGENTS.md](sandbox/AGENTS.md) is a short note with the core rules: work
here, never SSH elsewhere and delegate only through T3 to linked sandboxes, the host and your devices are blocked,
and which commands need you. It reaches
Claude, Codex and OpenCode through their system config, which adds to your agent-config's instructions instead of
replacing them. The `t3-sandbox` skill ([sandbox/skills/t3-sandbox](sandbox/skills/t3-sandbox/SKILL.md)) holds the
how-tos for updates, snapshots, VMs, the desktop and sending fixes as pull requests to this repo, and `up` links it
into each agent's skills folder. agy has no system config that T3 passes on, so it reads the rules from the skill's
description. Nothing writes your own instruction files, and a skill of yours named `t3-sandbox` wins over this one.
A skills folder reached through a link, the folder itself or a parent such as `~/.gemini`, is in your own tree, so
`up` skips it and prints a line saying so; for agy, that means no sandbox rules. To fix it, link your skills into
the folder one by one instead of linking the whole folder.

Memory, CPUs and CPU priority have [limits](#limits) you can change. Deferred decisions are in
[TODO.md](TODO.md).

### VMs in the sandbox

`t3-sandbox up` passes the host's `/dev/kvm`, `/dev/vsock` and `/dev/vhost-vsock` into every sandbox, so agents can
run QEMU with KVM or Incus VMs, such as this repo's host tests. QEMU needs only `/dev/kvm`. Incus also needs the two
vsock devices to talk to its agent in each VM. The `agent` user is in the sandbox's `kvm` group, which owns the
devices after each boot, and `up` and `doctor` check that T3's agents can open them. Incus in the sandbox looks for
KVM only when it starts, so if it was already running, restart it there with `sudo systemctl restart incus`.

The host needs hardware virtualization turned on, so that `/dev/kvm` exists; `up` stops with a message if it
doesn't. That rules out most cloud VMs without nested virtualization. On a sandbox set up before VMs were always on,
the first `up` adds `agent` to the `kvm` group and restarts the agent's user manager, which restarts T3 once. The KVM code in the host's kernel then becomes reachable from the sandbox. KVM escapes are rare, and the
sandbox already shares the host's kernel, so this adds to the kernel code an agent can reach without changing the
kind of risk.

When the host has GPU render nodes (`/dev/dri/renderD*`), `up` also passes them into the sandbox so QEMU can
use `virtio-gpu-gl` with an EGL display. Passing these nodes makes the host's GPU kernel driver reachable from the
sandbox. Only render nodes are passed through, so the sandbox gets GPU rendering and compute without display
mode setting.

Provisioning doesn't install Incus in the sandbox. Install it there with
`sudo apt install incus ovmf qemu-utils qemu-system-modules-spice`: QEMU merely recommends the last three, the VM
firmware, disk tools and display module, and Incus can't start a VM without them, so an install that skips
recommends needs them named. Incus in the sandbox also needs two changes to its defaults. Create its bridge with
`incus network create incusbr0 ipv4.firewall=false ipv6.firewall=false`, because an unprivileged container can't
add one of its firewall rules. On a host with AppArmor, such as Ubuntu, also run
`incus profile set default raw.apparmor=signal,`. There, each VM's AppArmor profile stacks with the container's,
and the stacked profile blocks the signals QEMU sends its own threads.

## Desktop

An XFCE desktop that you and the agents share, for apps that need a screen. It runs only while started. Run
`t3-sandbox desktop` and open the address it prints on any of your tailnet devices to watch the desktop and take
over mouse and keyboard. Agents start it themselves with `t3-sandbox-desktop` inside the sandbox, so they can
also hand you the address. They take screenshots with `scrot` and click and type with `xdotool`, as the
[`t3-sandbox` skill](sandbox/skills/t3-sandbox/SKILL.md) tells them. `t3-sandbox desktop stop` ends the session, as does logging out
of XFCE.

The first start installs its packages, which takes a minute or two: a 130 MB download that takes 530 MB of disk.
While running it uses about 150 MB of memory; stopped, it uses none. The display is a fixed 1280x800, so the
agents' screen coordinates don't change when you resize your window; your browser scales it to fit.

The address is `https://<name>.<tailnet>.ts.net:8443/`, a Tailscale Serve port of its own, so it's on the tailnet
only. The tailnet policy grants that port to your own devices, by your login, and never to other members of your
tailnet or to other sandboxes, which may reach T3 on 443 (see
[Linking sandboxes to each other](#linking-sandboxes-to-each-other)). Older versions served the desktop at
`/desktop` beside T3; `up` removes that and you add the desktop's rule to the policy
([host/tailnet-policy.md](host/tailnet-policy.md), step 2). It carries a VNC password in the part after `#`, which browsers don't send to the server. The
password is new on every start, so an address you shared stops working once the desktop restarts. It guards against
other people on your tailnet, since anyone in the desktop has the agent's root.

## Working on this repo

`make check` lints the scripts, `make packages` builds the .deb, .rpm and Arch package, and
`make test-host DISTRO=images:debian/13` installs that distro's package in a throwaway VM and tests host setup
(needs Incus and about 8 GiB of free RAM). On typical PRs, CI runs the sandbox suite and the Ubuntu host test;
PRs that touch packaging, NixOS, selected host scripts (setup, creation, limits, storage, networking, stay-awake,
upgrade, uninstall), or the workflow (or carry the `full-ci` label), pushes to `main`, and release tags run the
full five-distro matrix. The Windows workflow runs the
installer on GitHub's Windows runner when `windows/` changes.

Agents read `sandbox/AGENTS.md` and the skill in `sandbox/skills/` inside the sandbox, where the `t3-sandbox` command
and its settings don't exist. Describe what an agent can check there, and name a host setting only as what the user
changes.

To release: bump `version` in `bin/t3-sandbox` in a PR, merge it, then tag that main commit `v<version>` and push
the tag. The Packages workflow builds and waits for `abdulrahman-aj-release` to approve the `release` environment;
only then does it sign, publish the GitHub Release and the pacman repo, and deploy the apt and dnf repos and the Windows installer to Pages.
The Repos workflow then installs it from the published repos on each distro (`make test-repos` does the same locally).
Tags can't be moved or deleted; fix a bad release with a new version.
