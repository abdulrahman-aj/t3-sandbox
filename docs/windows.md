# Windows hosts: design

Status: the installer is built (`windows/`). Spike gates 1 and 3 to 7 have passed, gate 4 with one exception, and
gates 2 and 8, which need restarts at the machine, decide whether it ships (see [Results](#results)).

## Goal

A PC that dual-boots Linux and Windows has no sandbox while it runs Windows. This design adds one, with three
requirements:

1. Setup on a new Windows machine takes one command and as few manual steps as the platform allows.
2. Agents can run VMs inside it, as on Linux.
3. The user games on the same machine, so the sandbox's share of CPU and memory can be lowered quickly, any time.

The Windows sandbox is a second sandbox, separate from the one on the Linux boot. It has its own disk, provider
sign-ins and Tailscale device, and work moves between the two through pushed Git. One Windows user owns it: WSL
distros and `.wslconfig` are per Windows user.

Windows 10 is out of scope. Both `nestedVirtualization` and `vmIdleTimeout` work only on Windows 11
([WSL settings](https://learn.microsoft.com/en-us/windows/wsl/wsl-config)), and Windows 10 support ended in
October 2025. The installer refuses to run there.

## Architecture

WSL2 runs a dedicated Debian 13 distro named `t3-sandbox`. Inside it, the deb package from the signed apt repo runs
as on a Linux host: Incus, the sandbox container, snapshots, the capped storage pool, the LAN block, KVM,
`limits` and `doctor`. The Windows side is a PowerShell installer, WSL settings and a small `t3-sandbox` command for
PowerShell.

The current WSL kernel (6.18) builds in or ships as modules what the sandbox needs: KVM for Intel and AMD,
vhost-vsock (as a module), btrfs, nftables and bridges
([config-wsl](https://github.com/microsoft/WSL2-Linux-Kernel/blob/linux-msft-wsl-6.18.y/arch/x86/configs/config-wsl)).

The Linux scripts needed a few changes for a host that isn't on the tailnet itself:

- `doctor` checks T3 with `curl` to the sandbox's tailnet address from the host. The WSL distro has no Tailscale, and
  T3 and Tailscale Serve listen only inside the container, so on a host off the tailnet the check runs `curl`
  inside the sandbox instead, and an `info` line says that it couldn't check from your devices. The spike confirmed
  both halves: with Windows' Tailscale off, the host's `curl` fails, and the same URL fetched inside the sandbox
  answers.
- `doctor` checks that the stay-awake service holds a logind idle inhibitor. In the distro that inhibitor can't keep
  Windows awake, and the distro can't see the Windows start-at-boot task, so on WSL doctor prints an `info` line
  pointing to `powercfg /requests` instead.
- `connect.sh` copies the host's Git identity and `gh` token into the sandbox. A fresh distro has neither, so the
  installer seeds them (below).
- `T3_SANDBOX_NAME` must live in the distro's `~/.config/t3-sandbox/config`, not just the environment of the first
  `up`. Otherwise a later `up` makes a second sandbox under the default name.

Rejected:

- **A Hyper-V VM managed by a script.** It starts at boot without a login, runs a normal distro kernel with
  AppArmor, and is isolated from the user's other WSL use: `.wslconfig` is global
  ([#42323](https://github.com/microsoft/WSL/issues/42323) asks for a per-distro idle timeout), and any
  `wsl --shutdown`, from Docker Desktop or a WSL update, stops every distro. But Windows Home can't install Hyper-V
  ([Microsoft](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/get-started/install-hyper-v)),
  and it needs image and cloud-init plumbing. It is the fallback if WSL fails a spike gate, and the better choice on
  Windows Pro for a user who also runs Docker Desktop.
- **Incus's Windows client.** It still needs a Linux server, so it adds nothing.
- **A project-built `.wsl` image.** A tarball to build and host per release, for what stock Debian plus `wsl.conf`
  and apt already do.
- **T3 directly in the WSL distro, without Incus.** It loses snapshots and the LAN block, and leaves Windows interop
  within the agents' reach.

## Setup flow

The user runs one line in PowerShell:

```powershell
irm https://abdulrahman-aj.github.io/t3-sandbox/install.ps1 | iex
```

The script first saves a copy of itself and the files it uses (`windows/` in this repo) to
`%LOCALAPPDATA%\t3-sandbox`, so it can relaunch elevated and resume after a reboot. Every step checks before it
changes anything, so a second run changes nothing, and running it again repairs and updates. To put the distro's
disk on another drive, pass `-Location`:
`& ([scriptblock]::Create((irm https://abdulrahman-aj.github.io/t3-sandbox/install.ps1))) -Location D:\WSL\t3-sandbox`.

| Step | Who |
|---|---|
| Check Windows 11, at least 16 GiB of RAM, firmware virtualization (`VirtualizationFirmwareEnabled`), free disk and WSL version | script |
| Turn on VT-x or AMD-V in the firmware if it's off | **user**, only if needed |
| Relaunch elevated | **user** approves UAC |
| Set the Windows Time service to start automatically and resync the clock. A dual-boot PC's clock can be hours off after Linux set it, and apt then rejects Debian's signed indexes | script |
| Install WSL from its GitHub release's MSI, checked against a pinned SHA-256, if WSL is missing or older than the tested release. `wsl --install` does nothing when run without a desktop session, as over SSH, and the Store may need a sign-in. The install stops every running distro, so right before it, setup names the running distros and asks first, and stops if the answer is no. It also asks when it can't tell: a Store (MSIX) or built-in WSL has no MSI `wsl.exe`, so it asks through System32's `wsl.exe` | script, **user** only if distros may run |
| Turn on Virtual Machine Platform with DISM if it's off. It's off on a clean Windows 11 and on if WSL or Docker Desktop was installed before | script |
| Reboot, only if the MSI or the previous step asks for one. A one-time elevated at-logon task resumes the script, so there's no second UAC prompt | **user** picks when |
| Merge `.wslconfig` (see below) and report what changed. If WSL is running, the changes wait for the next restart, because applying them needs `wsl --shutdown`, which stops every distro | script |
| `wsl --install -d Debian --name t3-sandbox --no-launch`, with `--location` if the user passes a drive | script |
| As root (`windows/distro-setup.sh`): write `/etc/wsl.conf` (systemd on; interop, Windows PATH and automount off; default user `agent`), add the `eth0` MTU unit (see [Networking](#networking-and-the-lan-block)), add the apt repo, install or upgrade the package (it brings `sudo`, `git` and `gh`), create user `agent` with passwordless sudo | script |
| Write the distro's `~/.config/t3-sandbox/config`: `T3_SANDBOX_NAME=<computer>-win-sandbox`, unless the file already sets it. Remove the `T3_SANDBOX_VMS=1` line that older versions wrote | script |
| `wsl --terminate t3-sandbox` while a `wsl.conf` change waits for a restart, so systemd and the default user take effect. A marker, written just before the file, records the distro's PID 1, so a retry after a failed run still restarts it | script |
| Copy the Windows user's Git name, email and `gh auth token` into the distro if they exist | script |
| Type a Git name and email if neither Windows nor the distro has them, since `up` refuses to give the sandbox an empty identity | **user**, only if needed |
| Sign in to GitHub with `gh auth login` and a device code if the distro isn't signed in and Windows had no token, or one that the distro's `gh` refused (such as a `GH_TOKEN` without `read:org`) | **user**, only if needed |
| Put `t3-sandbox.cmd` on the user's PATH. It handles `uninstall-windows` itself and forwards everything else to `wsl.exe -d t3-sandbox --exec t3-sandbox %*` | script |
| Start the tray icon (`windows/tray.ps1`) at each logon, from the user's `Run` registry key, and restart it after setup. It runs under `conhost.exe --headless`, so no console window shows even when Windows Terminal is the default console | script |
| Register the start-at-boot task and start it (see below) | script |
| Check that the distro has `/dev/kvm`, which `up` requires. WSL applies `nestedVirtualization=true` only after `wsl --shutdown`, which stops every distro, so without KVM setup names the running distros and asks to run it, then restarts the boot task. If the answer is no, setup stops before `up` and says to run `wsl --shutdown` and setup again | script, **user** only if needed |
| Run `t3-sandbox up` | script |
| Sign in to Tailscale, then the agent providers, as on Linux | **user** |

The name differs from the Linux sandbox's on purpose: both boots usually share a computer name, and the default
`<computer>-sandbox` would collide on the tailnet.

The PowerShell `t3-sandbox` command makes `t3-sandbox shell`, `limits`, `doctor`, `pair` and `snapshot` work as on
Linux. `t3-sandbox uninstall-windows` runs `t3-sandbox destroy` first, so the sandbox logs out of Tailscale, then
unregisters the distro, removes the task, the tray icon and the command, and lists the `.wslconfig` settings it
added.

The tray icon runs in the user's session, since the boot task runs in session 0, where no icon can show. It asks
`t3-sandbox _status` in the distro, only while the distro runs, so it never restarts a distro that `wsl --shutdown`
stopped. Its Update reruns the newest `install.ps1` from Pages with `-Update`. When the Windows side needs nothing
new (WSL is current, the boot task exists and runs the release's `keep-running.ps1`), that upgrades the distro's package
and runs `t3-sandbox up` without asking for administrator approval or restarting the boot task. Otherwise it runs the
full setup, with its one prompt.

The task and the command come before `up`, so a failed `up` leaves a machine where `t3-sandbox up` in a new
terminal picks up where it stopped.

A pre-authorized Tailscale auth key could skip the Tailscale login, but means storing a key. Not in v1.

## Keeping it running

WSL stops a distro when nothing attaches to it, even with systemd services running: "systemd services will NOT keep
your WSL instance alive" ([blog](https://devblogs.microsoft.com/commandline/systemd-support-is-now-available-in-wsl/)).
`[general] instanceIdleTimeout=-1` turns that off; `vmIdleTimeout=-1` alone isn't enough
([WSL settings](https://learn.microsoft.com/en-us/windows/wsl/wsl-config),
[#13291](https://github.com/microsoft/WSL/issues/13291)). Both settings are global, so the user's other distros stay
running too.

To start before anyone logs in, a scheduled task named `t3-sandbox` runs `windows/keep-running.ps1` at startup,
which calls `C:\Program Files\WSL\wsl.exe -d t3-sandbox -u root --exec true`, retrying for 10 minutes in case the
WSL service isn't ready yet. WSL 2.0 and later can run from session 0 when called
by that path, not the `System32` stub ([#9231](https://github.com/microsoft/WSL/issues/9231),
[September 2023 update](https://devblogs.microsoft.com/commandline/windows-subsystem-for-linux-september-2023-update/)).

The task's logon type decides whether the user types a password:

- S4U ("do not store password") needs no password and works with PIN-only accounts. It can't use network
  credentials, which the sandbox doesn't need: automount is off and its disk is local. The installer tries it first.
- "Run whether user is logged on or not" with a stored password, if S4U fails.
- At logon, if pre-login start doesn't work at all. No password, but the sandbox waits for a login.

The installer finds out which works by starting the task, because Task Scheduler runs a started task under its logon
type, as it would at boot. Every run restarts the task it finds, new or left by an earlier run, and only a line the
task logs after that restart counts. If it doesn't log that it started the distro within 90 seconds, or Task Scheduler
refuses to register it, an S4U task gets the next fallback: the installer asks for the Windows password, and an empty
answer picks the at-logon task. A task that works stays as it is, so a re-run doesn't ask for the password again. On
the spike machine, S4U tasks ran `wsl.exe` and saw the running distro, at both the limited and the highest run level,
so the task runs limited. Both the boot task and the resume task may start and keep running on battery, which Task
Scheduler's defaults forbid.

Anything that runs `wsl --shutdown`, such as Docker Desktop or a WSL update, stops the sandbox until the next boot or
a manual `t3-sandbox up`.

Windows' default sleep timer would take the sandbox offline whenever the PC is idle. The start-at-boot task keeps
the PC awake, as the stay-awake service does on Linux. While the distro runs, the task
holds `SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED)`. That blocks idle sleep only. The display still
turns off on its timer, and sleep from the Start menu, the lid or the power button still works. The flag lasts only
while the thread that set it runs, so the task stays running and checks every minute that the distro still runs,
instead of starting it and exiting. The installer registers it with no execution time limit, because Task Scheduler
otherwise stops a task after 3 days. Its request shows in `powercfg /requests`. `T3_SANDBOX_STAY_AWAKE=0` in the
distro's `~/.config/t3-sandbox/config` turns it off, as on Linux; the task reads that file through `wsl.exe` every
minute, so the change needs no `up`. On the spike machine, `powercfg /requests` listed the task's `powershell.exe`
under SYSTEM while it ran, and the request went away when it stopped. The task logs what it does to
`%LOCALAPPDATA%\t3-sandbox\keep-running.log`.

On the spike machine, Windows ignored a request made before a sleep. Tests on 2026-12-03, with the AC sleep timer at 2
minutes, showed this for `SetThreadExecutionState` and `PowerSetRequest` from session 0: when the request predated the
sleep, the PC slept on its idle timer 2 minutes after a power-button wake, though `powercfg /requests` still listed
the request. A request made after the wake, by either API, kept the PC awake for the 7 minutes watched. So after each
wake the task drops its request, and makes it again once its next check finds the distro running and staying awake
still on, which logs `keeping the PC awake` again. A first version of this change, which
checked once a minute, made the request again 11 seconds after a wake, and the PC stayed awake for the 7 minutes
watched. A kernel request ("Legacy Kernel Caller: Sleep Idle State Disabled") had held the PC awake on its own in an
earlier run, so that run told Windows to ignore it with `powercfg /requestsoverride`.

The task finds sleeps by comparing two counters every 5 seconds: `GetTickCount64` counts time asleep and
`QueryUnbiasedInterruptTime` doesn't, and neither follows clock changes. When the difference grows by more than 5
seconds, Windows slept. On the spike machine the counters' total matched the event log's, 32,493 seconds against 32,525 over about nine
sleeps.

Staying awake also avoids a failure that a spike on 2026-12-02 found. After the Windows machine slept and woke,
tailscaled in the sandbox couldn't reach Tailscale's control plane: its requests timed out after 2 minutes, so Serve
couldn't get its TLS certificate and HTTPS failed. It recovered only after `systemctl restart tailscaled` in the
sandbox. Manual sleep can still cause it, so the start-at-boot task also restarts tailscaled in the sandbox after
each wake it finds, as above. That needs no second task on Windows' wake event. A run of the task that finds the distro
already running, as when setup restarts the task, restarts tailscaled after its first round too, since the run it
replaced may not have noticed a sleep yet. WSL's clock can also drift after sleep, which breaks TLS until it resyncs;
gate 2 shows whether that needs a fix too.

## VMs inside the sandbox

Intel needs VT-x with EPT. AMD needs Windows 11. A July 2026 report ran KVM inside WSL2 on AMD: the first nested VM
ran at normal speed, and a VM nested inside that one was unusably slow
([Proxmox forum](https://forum.proxmox.com/threads/proxmox-nested-in-kvm-in-wsl2-on-windows-host-works-on-intel-cpus-uselessly-slow-on-amd-cpus.184744/)).
The sandbox's VMs are at the first level, but a test that boots VMs inside its VMs would hit the slow case. An October
2026 Windows update hid nested virtualization from WSL on some machines; KB5127936 fixed it on Windows 11 25H2 and
26H2 ([#41917](https://github.com/microsoft/WSL/issues/41917)).

The container shares the WSL kernel, so passing `/dev/kvm` and the vsock devices into it adds no hypervisor layer.
vhost-vsock loads after `wsl --update` ([#40332](https://github.com/microsoft/WSL/issues/40332)); a 2024 report of
Incus VMs failing ([#11167](https://github.com/microsoft/WSL/discussions/11167)) predates that. Nobody had published a
report of Incus VMs working inside a container under WSL; the spike's gate 1 booted one (see [Results](#results)).

## Networking and the LAN block

Keep WSL's default NAT mode. The sandbox then sits behind two NAT layers. Mirrored mode exposes more of the host
network and is untested with Incus bridges.

From a device on the same LAN, expect DERP unless the router supports hairpin NAT, for the reason the README's LAN
block section gives. In the spike, every path to and from the sandbox went through DERP, with Windows' Tailscale on
or off, and a 256 MiB download through T3's HTTPS ran at about 1.4 MB/s.

WSL's network interface has an MTU of 1280, which Tailscale's docs call "not large enough for Tailscale to
function". When tailscaled runs in the distro, it raises that interface to 1340
([Tailscale](https://tailscale.com/docs/install/windows/wsl2)). Here tailscaled runs in the container, so that
workaround never touches the distro's interface. The installer must raise the distro's `eth0` MTU to at least 1340
itself, at every boot. With it at 1340, packets of 1340 bytes leave the sandbox, larger ones get "fragmentation
needed" back from the bridge, and large transfers complete intact.

Tailscale on Windows and Tailscale in the sandbox shouldn't carry each other's traffic; Tailscale warns that traffic
"from WSL 2 over Tailscale on the Windows host will not work".

The LAN block filters by destination. The WSL subnet and Windows gateway (172.16.0.0/12) and the home LAN
(192.168.0.0/16) fall in the blocked ranges, and the spike confirmed that the sandbox can't reach the Windows
gateway, Windows' LAN address, the distro or the router, while github.com still works.

Windows' tailnet address (100.64.0.0/10) is in the blocked ranges too, but the block covers it only while the
sandbox's own Tailscale is down. While it runs, tailnet addresses route over the sandbox's `tailscale0`, which never
crosses the bridge or its ACL. The sandbox then reaches Windows as any tailnet device can. On the spike machine,
Windows' firewall let the tailnet reach SSH, which the spike opened to the LAN as well, and ports 135, 445 (SMB) and
5040, which it closes to the LAN. Tailnet policy can close that (see [Open questions](#open-questions)).

## Disk

The distro's disk is an `ext4.vhdx`, on `C:` unless the user passes `--location`. It grows on demand and doesn't
shrink by itself. The storage pool cap (`T3_SANDBOX_POOL_SIZE`, default 100 GiB) still holds inside it, but space the
sandbox frees isn't returned to Windows without a compact or sparse mode. `wsl --manage t3-sandbox --compact`
compacts a stopped distro ([PR #40481](https://github.com/microsoft/WSL/pull/40481)), so it means a short outage. WSL 3.0.2 re-enabled sparse mode as experimental
([PR #41726](https://github.com/microsoft/WSL/pull/41726)), and a VHDX corruption report is still open
([#10609](https://github.com/microsoft/WSL/issues/10609)), so v1 leaves it off.

Freed space does get through both filesystems on its own: the pool's btrfs discards asynchronously, the loop device
punches holes in the pool's file, and the distro mounts its ext4 with `discard`. In the spike, deleting 10 GiB in the
sandbox freed it in the distro within a minute, while the VHDX stayed at its peak until a compact. The compact took
24 seconds and brought the VHDX back to its size before the write.

## Memory, CPU and gaming

Two layers limit the sandbox:

- **WSL's ceiling** in `.wslconfig`: `memory=` and `processors=`. WSL defaults to half of host RAM, which leaves the
  container less than its 16 GiB default limit on a 32 GiB machine once the WSL kernel, Debian and Incus take their
  share. The installer sets `memory=` to the larger of half the host's RAM and the host's RAM minus 8 GiB, and
  leaves `processors=` at all cores. It refuses hosts with less than 16 GiB. Changing
  either needs `wsl --shutdown`, which restarts the sandbox, so the user rarely touches it.
- **The sandbox's limits**, changed live with `t3-sandbox limits` as on Linux: memory, CPUs, CPU priority.

On Windows, CPU priority inside the sandbox doesn't help a game. It only ranks processes inside the WSL VM, and
Windows schedules the VM as a whole. What frees CPU for a game is fewer CPUs (`t3-sandbox limits cpus=2`) or pausing
the sandbox. In the spike, `t3-sandbox limits cpus=2` took the loaded WSL VM from 16 cores to 2 within ten seconds,
and Windows' total CPU from 100% to about 15%. A nested VM's QEMU runs in the sandbox's cgroup, so the cap covers it.

The WSL VM gives memory back without a restart. When a process in the sandbox freed 10 GiB, the VM's memory as
Windows sees it fell by that much within about 20 seconds, because WSL's kernel reports free pages to the host. Page
cache from a 10 GiB write left as quickly once the file was deleted. The memory limit is a slower lever for gaming:
`t3-sandbox limits` refuses a memory limit below what the sandbox's processes hold, so the user stops work first.
Past the limit, the kernel kills processes in the sandbox rather than swapping, because the sandbox's cgroup allows
no swap. In the spike it killed only the process that went over, and T3 kept running.

## Security

With interop on, root in the distro can run Windows programs as the user and read `C:` through `/mnt/c`. A container
escape would then reach the user's Windows account. The installer turns off interop and automount in `wsl.conf`.
That's defence in depth only: root in the distro can turn them back on. `.wslconfig` is global, so the installer
merges its settings and reports what it changed.

AppArmor is off under WSL. The WSL kernel builds it in but boots with SELinux as the default and no `lsm=` argument,
so Incus and Docker in the sandbox run without AppArmor profiles. Containment then rests on the unprivileged
container's ID mapping and seccomp. A `kernelCommandLine` in `.wslconfig` could turn AppArmor on for every distro;
that's untested (see [Open questions](#open-questions)).

Turning on Virtual Machine Platform changes Windows' boot configuration (the hypervisor launches at boot). It doesn't
touch the Linux boot loader or other disks, but on a dual-boot machine the user should know.

## Testing

GitHub's `windows-2025` runners can run WSL2 ([runner-images
#10563](https://github.com/actions/runner-images/issues/10563)), with occasional frozen jobs
([#14938](https://github.com/actions/runner-images/issues/14938)). KVM one more level down is probably not available
there. So:

- CI on `windows-2025` (`.github/workflows/windows.yml`, `test/windows-installer.ps1`): lint the PowerShell with
  PSScriptAnalyzer, run the installer with `-SetupOnly`, check the distro, run it again and check that the second
  run changes nothing. Then it checks that the tasks run on battery, that a run interrupted while it changes
  `wsl.conf` still restarts the distro when retried, and that a config without a final newline keeps its last line.
  It also runs the tray's `-Update` path, which must change nothing, and starts the tray icon, which must keep
  running without logging an error. Last, it starts the boot task, checks `powercfg /requests` and uninstalls. `-SetupOnly` skips the sign-ins and
  `t3-sandbox up`, which needs a Tailscale login.
- A self-hosted runner on a real Windows 11 machine for the VM path and reboots, triggered by hand.
- The Linux side keeps its existing tests, plus a test for `doctor` on a host without Tailscale.

## Distribution

The script lives on GitHub Pages next to the apt repo, versioned with releases: each release copies `windows/` to
`windows/` on Pages and `install.ps1` to the site's root (`release/publish.sh`), and the script fetches the other
files from the same deploy. Linux-side updates keep coming from
apt; running the script again updates the Windows side. A signed MSI or winget package needs an Authenticode
certificate and waits until someone needs it.

## Spike

Each item is a gate or an unknown, in order. The spike runs on a Windows 11 boot of a real machine, with the user's OK
for turning on Virtual Machine Platform there.

1. **KVM gate.** After a cold reboot, with no manual `modprobe`: `/dev/kvm` and `/dev/vhost-vsock` in the distro,
   then `incus launch --vm` in the distro, then the repo's host test inside the sandbox with `T3_SANDBOX_VMS=1`.
   Record the CPU vendor and time a VM boot against the same machine's Linux boot.
2. **Lifecycle gate.** Cold boot without logging in, with the S4U task, and reach T3 over HTTPS from another device.
   Log in, log out, sleep and resume, and check again. Then, right after a wake, leave it idle past a short sleep
   timer: it must not sleep, the display must turn off, and `powercfg /requests` must list the task.
3. **Unchanged scripts.** A full `t3-sandbox up`, then `doctor` with Windows' Tailscale off. Also the kernel modules
   check in `setup.sh`, the btrfs loop pool, nftables, AppArmor (the WSL kernel doesn't enable it by default), and the
   sandbox's timezone, so nightly jobs run at local night.
4. **LAN block.** PR #12's checks plus the Windows gateway, Windows' LAN address and Windows' tailnet address as
   targets.
5. **Tailscale.** `tailscale netcheck` and `tailscale ping` with Windows' Tailscale on and off, and a large transfer
   over Tailscale (a big file through T3's HTTPS) to catch MTU drops.
6. **Resources.** Load the sandbox's CPU and memory, including a nested VM, then lower its limits live and watch the
   WSL VM's CPU and memory in Task Manager, without `wsl --shutdown`.
7. **Disk.** Inside the sandbox, write and delete 10 GiB, then stop the distro, compact the VHDX and compare its size, to see whether
   freed space gets through both the btrfs pool and ext4.
8. **Installer replay.** From a clean Windows, interrupt at the reboot and confirm the resume makes exactly one
   distro and one task, with one UAC prompt in total.

If gate 1 or 2 fails, try the Hyper-V fallback on the same machine before giving up.

### Results

The spike ran on 2026-12-02 on a Windows 11 machine with an AMD Ryzen 7 9700X, WSL 3.0.5 and its 6.18 kernel. Gates
3 to 7 used the `login-free-up` branch (#26) merged with the LAN block (#12), installed in the distro.

1. **KVM: passed.** After a cold reboot, with no manual `modprobe`, `/dev/kvm` was in the distro, and QEMU ran with
   KVM and vsock. An Incus VM inside the sandbox booted to its first exec in 19.4 seconds. The VM needed `ovmf`,
   `qemu-utils` and `qemu-system-modules-spice` installed in the sandbox first, which provisioning leaves out on Linux
   hosts too. Two parts weren't run: the repo's host test inside the sandbox with `T3_SANDBOX_VMS=1`, and a timed
   boot on the same machine's Linux install, so there's no comparison.
2. **Lifecycle: not run yet.** It needs restarts, a login and a sleep at the machine, with the installer's
   start-at-boot task in place.
3. **Unchanged scripts: passed.** `t3-sandbox up`, run again on an existing sandbox, asked nothing and ended with one
   pairing link. It moved the running sandbox onto the LAN block's bridge without breaking Tailscale or Serve. With
   Windows' Tailscale off, `doctor` failed two checks. T3 failed as [Architecture](#architecture) predicts. Stay-awake
   failed because `make install`, which the spike used, doesn't install the stay-awake service; with the service
   installed, the check would pass without keeping Windows awake. The kernel modules check in setup.sh passes because
   WSL mounts its modules at `/usr/lib/modules/<version>`, and btrfs, loop, bridge, tun, KVM and vhost-vsock need no
   `modprobe`. The pool is btrfs on a loop file as on Linux, and nftables renders the LAN block's ACL. The sandbox's
   timezone matched Windows', so the nightly update runs at local night. AppArmor is off (see [Security](#security)).
   A first `up` on a fresh distro wasn't covered; it needs a Tailscale login and belongs to gate 8.
4. **LAN block: passed, except Windows' tailnet address.** A container on Incus's default bridge reached every target,
   so each refusal counts. The sandbox couldn't reach the Windows gateway, Windows' LAN address, the distro or the
   router, and another sandbox couldn't reach the sandbox. It reached Windows' tailnet address over its own Tailscale
   (see [Networking](#networking-and-the-lan-block)). It also reaches WSL's DNS proxy on port 53 of a distro address,
   the README's known gap for port 53, which adds nothing because the bridge's DNS forwards there anyway.
5. **Tailscale: passed.** `netcheck` found UDP and the nearest DERP region with Windows' Tailscale on and off.
   `tailscale ping` in both directions answered through DERP only. A 256 MiB file through T3's HTTPS arrived intact
   in both states. Packets of 1340 bytes leave the sandbox and larger ones get "fragmentation needed", so path MTU
   discovery works. No direct path formed, so WireGuard over a direct UDP path went untested.
6. **Resources: passed.** Under 16 busy loops, a 10 GiB process and a loaded nested VM, `limits cpus=2` freed
   Windows' CPU within ten seconds, and freed memory went back to Windows in about 20 seconds (see
   [Memory, CPU and gaming](#memory-cpu-and-gaming)).
7. **Disk: passed.** Discards reach the distro's ext4, and a compact returns the space (see [Disk](#disk)). After
   `wsl --terminate` and a restart, the sandbox ran within 7 seconds and T3 answered within 13.
8. **Installer replay: not run yet.** It needs a Windows without Virtual Machine Platform or the distro.

Known gaps the spike found, to fix before Windows ships:

- After the sandbox restarts, its agent user can't open `/dev/kvm` or `/dev/vhost-vsock`, on Linux hosts too. A
  separate fix is in progress.

## Open questions

- Store a Tailscale auth key to skip the login, or keep the manual login?
- Should `t3-sandbox pause` exist on Windows, given CPU priority doesn't help there?
- How should the sandbox be kept off Windows over the tailnet? Tagging it and denying it the owner's other devices
  in tailnet policy would do it (TODO.md's "Tailnet access"), or the docs can list it as a gap.
- Should the installer turn AppArmor on with a `.wslconfig` `kernelCommandLine`, which applies to every distro, or
  accept seccomp and ID mapping alone?
