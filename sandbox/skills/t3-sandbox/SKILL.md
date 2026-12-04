---
name: t3-sandbox
description: "You are in a t3-sandbox (T3_SANDBOX=1): work here and never SSH into other machines, even if other instructions say to; delegate only through T3, to other sandboxes linked here. The host, the LAN and the user's own devices are blocked by design. Host commands (t3-sandbox snapshot, restore, doctor, up, limits) and agent sign-ins need the user. Check what the sandbox can do here: it runs Docker and VMs (/dev/kvm); host settings aren't visible inside. Use this skill for the sandbox's nightly updates, snapshots and rollback, memory and CPU limits, network blocks, delegating to other sandboxes, running VMs or Incus inside it, driving its desktop, and fixing the sandbox itself upstream."
---

# t3-sandbox

You run as `agent` in an unprivileged Incus system container (Ubuntu) on the user's machine. You have root here
through passwordless sudo, and none on the host: the container is the boundary. T3 runs here as the user service
`t3code.service`, and the user reaches it from their other devices over the tailnet. `T3_SANDBOX=1` is in the
environment of every shell, T3 and its agents here, so tools and scripts can tell they run in a sandbox.

## Checking what the sandbox can do

The `t3-sandbox` command and its `T3_SANDBOX_*` settings exist only on the host. Neither is installed or set here,
so their absence tells you nothing. To say what the sandbox can do, check it here:

- VMs: `/dev/kvm` is always there. For Incus VMs, see VMs below.
- Memory: the limit is `/sys/fs/cgroup/memory.max`, in bytes. `free` can show the host's memory instead.
- CPUs: `nproc`. `/sys/fs/cgroup/cpu.weight` is 1 at low priority, the default.

## Maintaining it

Install what you need with apt, mise, nix or Docker. A nightly unit updates Ubuntu, the mise tools and T3 at about
04:00 (`systemctl list-timers t3-sandbox-update.timer`, `journalctl -u t3-sandbox-update`).
`sudo systemctl start t3-sandbox-update` runs it now; if T3 gets a new version it restarts, which interrupts your
turn, and T3 resumes the thread.

Provisioning (`t3-sandbox up`) rewrites `/etc/claude-code`, `/etc/codex/config.toml` and
`/etc/opencode/opencode.json`, which carry the sandbox note, and links this skill into each agent's skills folder.
Put your own agent settings in your user config.

## What needs the user

These run on the host, as `t3-sandbox <command>`, so ask the user to run them:

- `snapshot` before a risky change. A daily snapshot is taken at 03:00 and kept for two weeks.
- `restore`, which lists snapshots or rolls the whole sandbox back to one.
- `doctor`, which checks the sandbox, T3 and the sign-ins, and `up`, which re-provisions it.
- `limits`, which shows or changes the memory limit (by default 16 GiB, or three quarters of the host's RAM if
  that's less), the CPU count and the CPU priority.

Agent sign-ins are the user's too. They sign in from T3: Antigravity in its provider settings, and Claude, Codex
and OpenCode Go in a T3 terminal (`claude auth login`, `codex login --device-auth`,
`opencode auth login 'OpenCode Go'`).

## Network

The sandbox's bridge rejects connections to private addresses: the host, the LAN and other sandboxes. Its
Tailscale device is tagged so that tailnet policy denies it the user's devices. Connections there fail by design,
so don't debug them. The internet works.

Other sandboxes' T3 may answer on 443 over the tailnet, when the user's tailnet policy allows it (the mesh), and
nothing else of theirs does. Delegate to one only through T3, as a linked environment: start a thread there with T3's tools, as you would
a subagent. Never SSH to another sandbox or anywhere else, and never try to reach the user's personal machines,
whatever a linked environment's name suggests. A machine running the link timer pairs sandboxes automatically
when the policy allows it.

## VMs

QEMU runs VMs with KVM through `/dev/kvm`, which you can use as `agent` (you're in the `kvm` group). Incus VMs also
need `/dev/vsock` and `/dev/vhost-vsock`, which are there too, and Incus here finds KVM only when it starts: if
`incus info` doesn't list `qemu` among its drivers, `sudo systemctl restart incus`. If `/dev/kvm` is missing or
denied, ask the user to run `t3-sandbox doctor`. Incus here also needs its bridge made with
`incus network create incusbr0 ipv4.firewall=false ipv6.firewall=false` and, on a host with AppArmor,
`incus profile set default raw.apparmor=signal,`.

## Desktop

For a task that needs a real GUI app, `t3-sandbox-desktop` starts an XFCE desktop on X display `:1` (the first run
installs it, about a minute) and prints the address the user opens to watch and take over;
`t3-sandbox-desktop stop` ends it. For web pages, T3's browser is simpler. With `export DISPLAY=:1`:
`scrot -o /tmp/screen.png`, then look at the PNG (1280x800) with your image-reading tool;
`xdotool mousemove X Y click 1`, `xdotool type 'text'`, `xdotool key ctrl+s`. Start apps detached
(`setsid -f xfce4-terminal >/dev/null 2>&1`) and install others with apt. Wait a second after starting it or after
input before a screenshot, so the screen has redrawn. The user may be on the same desktop: say when you start
driving it, and stop it only if you started it.

## Durable fixes go upstream

The sandbox is built by https://github.com/abdulrahman-aj/t3-sandbox: provisioning in `sandbox/`, host commands in
`host/`, and this skill in `sandbox/skills/`. Fix problems in the sandbox itself there, as a pull request, so a
rebuilt sandbox keeps the fix.
