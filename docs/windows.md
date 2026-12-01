# Windows hosts: design

Status: proposal. Nothing here is built yet. A hands-on spike on a real Windows 11 machine decides whether it ships.

## Goal

A PC that dual-boots Linux and Windows has no sandbox while it runs Windows. This design adds one, with two requirements:

1. Setup on a new Windows machine takes one command and as few manual steps as the platform allows.
2. Agents can run VMs inside it, as `T3_SANDBOX_VMS=1` allows on Linux.

The Windows sandbox is a second sandbox, separate from the one on the Linux boot. It has its own disk, provider
sign-ins and Tailscale device, and work moves between the two through pushed Git.

## Architecture

WSL2 runs a dedicated Debian 13 distro named `t3-sandbox`. Inside it, the existing deb package from the signed apt
repo runs as on any Linux host: Incus, the sandbox container, snapshots, the capped storage pool, the LAN block,
`T3_SANDBOX_VMS` and `doctor`. Nothing in the Linux scripts forks for Windows. The Windows side is one PowerShell
installer plus WSL settings.

The current WSL kernel (6.18) builds in or ships as modules what the sandbox needs: KVM for Intel and AMD,
vhost-vsock, btrfs, nftables and bridges
([config-wsl](https://github.com/microsoft/WSL2-Linux-Kernel/blob/linux-msft-wsl-6.18.y/arch/x86/configs/config-wsl)).

Rejected:

- **A Hyper-V VM managed by a script.** It starts at boot without a login and runs a normal distro kernel with
  AppArmor. But Windows Home editions can't install Hyper-V
  ([Microsoft](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/get-started/install-hyper-v)),
  and it needs image and cloud-init plumbing. It is the fallback if WSL fails the spike's lifecycle or KVM gates.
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

| Step | Who |
|---|---|
| Check Windows 11, firmware virtualization (`VirtualizationFirmwareEnabled`), free disk and WSL version | script |
| Turn on VT-x or AMD-V in the firmware if it's off | **user**, only if needed |
| Relaunch elevated | **user** approves UAC |
| Install WSL from its MSI or with `wsl --install --no-distribution --web-download`, no Microsoft Store | script |
| Reboot, only when Virtual Machine Platform was just turned on; a RunOnce entry resumes the script | **user** picks when |
| Merge `.wslconfig`: `instanceIdleTimeout=-1`, `vmIdleTimeout=-1`, `nestedVirtualization=true`, `memory=` | script |
| Install Debian as `t3-sandbox`; write `/etc/wsl.conf` with systemd on and interop, Windows PATH and automount off | script |
| Add the apt repo, install the package, run `t3-sandbox up`, with `T3_SANDBOX_VMS=1` when `/dev/kvm` exists | script |
| Sign in to Tailscale, then GitHub and the agent providers, as on Linux | **user** |
| Register a scheduled task that starts the distro at boot | script, **user** types the account password |

Re-running the script must be safe: after an interrupted reboot it resumes, and it never creates a second distro or
task.

Tailscale login could be automatic with a pre-authorized auth key, but that means storing a key. Out of scope for v1.

## Keeping it running

WSL stops a distro when nothing attaches to it, even with systemd services running. Microsoft's systemd
announcement says "systemd services will NOT keep your WSL instance alive"
([blog](https://devblogs.microsoft.com/commandline/systemd-support-is-now-available-in-wsl/)).
`[general] instanceIdleTimeout=-1` turns that off; `vmIdleTimeout=-1` alone isn't enough
([WSL settings](https://learn.microsoft.com/en-us/windows/wsl/wsl-config),
[#13291](https://github.com/microsoft/WSL/issues/13291)).

Starting before anyone logs in needs a scheduled task set to run at startup, "whether user is logged on or not", under
the account that installed the distro, calling `C:\Program Files\WSL\wsl.exe -d t3-sandbox -u root -- true`. Store-
installed WSL can't run from session 0 ([#9231](https://github.com/microsoft/WSL/issues/9231)), and the MSI install
can ([#8835](https://github.com/microsoft/WSL/issues/8835)). Windows asks for the account password to store such a
task; an account that signs in only with a PIN may not have a usable one. Unverified: whether the sandbox survives
logout, and how it behaves after sleep.

Anything that runs `wsl --shutdown`, such as Docker Desktop or a WSL update, stops the sandbox until the next boot or
a manual restart.

## VMs inside the sandbox

`nestedVirtualization` works only on Windows 11, so Windows 10 gets the sandbox without VMs. Intel needs VT-x with
EPT. AMD needs Windows 11, and one July 2026 report calls nested KVM under WSL2 "uselessly slow on AMD"
([Proxmox forum](https://forum.proxmox.com/threads/proxmox-nested-in-kvm-in-wsl2-on-windows-host-works-on-intel-cpus-uselessly-slow-on-amd-cpus.184744/)).
A recent Windows update also hid SVM from WSL on some AMD machines
([#41917](https://github.com/microsoft/WSL/issues/41917)).

The container shares the WSL kernel, so passing `/dev/kvm` and the vsock devices into it adds no hypervisor layer:
VMs the agents start run one level under WSL's VM. vhost-vsock now loads after `wsl --update`
([#40332](https://github.com/microsoft/WSL/issues/40332)); a 2024 report of Incus VMs failing
([#11167](https://github.com/microsoft/WSL/discussions/11167)) predates that. Nobody has published a report of
Incus VMs working inside a container under WSL.

## Networking and the LAN block

Keep WSL's default NAT mode. The sandbox then sits behind two NAT layers, and Tailscale connections may go through
relays more often. Mirrored mode exposes more of the host network and is untested with Incus bridges.

WSL's network has an MTU of 1280. Tailscale raises it to 1340 when tailscaled runs in the distro itself
([Tailscale](https://tailscale.com/docs/install/windows/wsl2)), but here tailscaled runs in the container, behind an
Incus bridge with MTU 1500, so large packets may be dropped. The installer may need to set the bridge MTU.

Tailscale on Windows and Tailscale in the sandbox shouldn't carry each other's traffic; Tailscale warns that traffic
"from WSL 2 over Tailscale on the Windows host will not work".

The LAN block filters by destination. The WSL subnet and Windows gateway (172.16.0.0/12), the home LAN (192.168.0.0/16)
and Windows' own tailnet address (100.64.0.0/10) all fall in the blocked ranges, so it should still block Windows and
the LAN. Unverified.

## Disk, memory and resource limits

The distro's disk is an `ext4.vhdx` under the install path. It grows on demand, up to 1 TB by default, and never
shrinks by itself ([Microsoft](https://learn.microsoft.com/en-us/windows/wsl/disk-space)). The 40 GiB pool cap
still holds inside it, but space the sandbox frees isn't returned to Windows without sparse mode or a manual compact.
Sparse mode had corruption reports before WSL 3.0.2 ([#13075](https://github.com/microsoft/WSL/issues/13075)).

WSL caps its VM at half of host RAM by default, below the sandbox's 16 GiB default limit on a 32 GiB machine, so the
installer sets `memory=`. `autoMemoryReclaim` returns cache to Windows.

The user games on the same machine. Two layers limit the sandbox:

- The sandbox's own limits (memory, CPUs, low CPU priority), which `t3-sandbox limits` changes live, as on Linux.
  This is the day-to-day control.
- WSL's ceiling in `.wslconfig` (`memory=`, `processors=`). Changing it needs `wsl --shutdown`, which restarts the
  sandbox, so the installer sets it once and the user rarely touches it.

## Security

With interop on, root in the distro can run Windows programs as the user and read `C:` through `/mnt/c`. A container
escape would then reach the user's Windows account. The installer turns off interop and automount in `wsl.conf`. That
is defence in depth only: root in the distro can turn them back on. `.wslconfig` is global, so its settings affect
the user's other distros too; the installer must merge, not overwrite, and say what it changed.

Turning on Virtual Machine Platform changes Windows' boot configuration (the hypervisor launches at boot). It doesn't
touch the Linux boot loader or other disks, but on a dual-boot machine the user should know.

## Testing

GitHub's `windows-2025` runners can run WSL2 ([runner-images
#10563](https://github.com/actions/runner-images/issues/10563)), with occasional frozen jobs
([#14938](https://github.com/actions/runner-images/issues/14938)). KVM one more level down is probably not available
there. So:

- CI on `windows-2025`: run the installer end to end with VMs off, lint the PowerShell with PSScriptAnalyzer, and
  re-run it to check it's idempotent.
- A self-hosted runner on a real Windows 11 machine for the VM path and reboots, triggered manually.
- The Linux side keeps its existing tests.

## Distribution

The script lives on GitHub Pages next to the apt repo, versioned with releases. Linux-side updates keep coming from
apt; re-running the script updates the Windows side. A signed MSI or winget package needs an Authenticode
certificate and waits until someone needs it.

## Spike

Each item is a gate or an unknown, in order. The spike runs on a Windows 11 boot of a real machine, with the user's OK
for turning on Virtual Machine Platform there.

1. **KVM gate.** `/dev/kvm` in the distro, then `incus launch --vm` in the distro, then the repo's host test inside
   the sandbox with `T3_SANDBOX_VMS=1`. Record the CPU vendor and time a VM boot against the same machine's Linux boot.
2. **Lifecycle gate.** Cold boot without logging in and reach T3 over HTTPS from another device. Log in, log out,
   sleep and resume, and check again. Leave it for 24 hours.
3. **Unchanged scripts.** `setup.sh` and `doctor` inside WSL: the kernel modules directory check, the btrfs loop pool,
   nftables, and AppArmor, which the WSL kernel doesn't enable by default.
4. **LAN block.** PR #12's checks plus the Windows gateway and Windows' LAN address as targets.
5. **Tailscale.** `tailscale netcheck` and `tailscale ping` with Windows' Tailscale on and off, and a large
   `git clone` to catch MTU drops.
6. **Task credentials** with a Microsoft account that signs in by PIN.
7. **Disk.** Write and delete 10 GiB, with and without sparse mode, and watch the VHDX size.
8. **Installer replay.** From a clean Windows, interrupt at the reboot and confirm the resume makes exactly one distro
   and one task.

If gate 1 or 2 fails, try the Hyper-V fallback on the same machine before giving up.

## Open questions

- Refuse Windows 10, or install there with VMs off?
- Store a Tailscale auth key to skip the login, or keep the manual login?
- Does the user's account have a password the scheduled task can store?
