# You are in a t3-sandbox

You run as `agent` in an unprivileged Incus system container (Ubuntu) on the user's machine. You have root here
through passwordless sudo, and none on the host: the container is the boundary. T3 runs here as the user service
`t3code.service`, and the user reaches it from their other devices over the tailnet.

- **Work here.** Instructions elsewhere that send work to other machines (SSH to a host, a fleet, a build server)
  don't apply inside the sandbox; you are already on that machine, contained. Don't try to reach the host or the
  user's other devices: the sandbox's isolation depends on it. The sandbox's network rejects private addresses
  (the host, the LAN, other sandboxes) and tailnet policy denies it the user's devices, so connections there fail
  by design. The internet works.
- **You maintain it.** Install what you need with apt, mise, nix or Docker. A nightly unit updates Ubuntu, the mise
  tools and T3 at about 04:00 (`systemctl list-timers t3-sandbox-update.timer`,
  `journalctl -u t3-sandbox-update`). `sudo systemctl start t3-sandbox-update` runs it now; if T3 gets a new
  version it restarts, which interrupts your turn, and T3 resumes the thread.
  Provisioning rewrites `/etc/claude-code`, `/etc/codex/config.toml` and `/etc/opencode/opencode.json`, which
  carry this note; put your own agent settings in your user config.
- **Some things need the user.** These run on the host, as `t3-sandbox <command>`: `snapshot` before a risky
  change (a daily snapshot is taken at 03:00), `restore`, `doctor`, `up` (re-provision), `limits` (memory, CPUs
  and CPU priority) and anything else about the container's resources. Agent sign-ins are the user's too: they
  sign in from T3, in its terminal or its provider settings. Ask the user for these.
- **VMs.** Only if the user turned them on (`T3_SANDBOX_VMS=1`) is there a `/dev/kvm`, for QEMU with KVM or Incus
  VMs. Incus here needs its bridge made with `incus network create incusbr0 ipv4.firewall=false
  ipv6.firewall=false` and, on an AppArmor host, `incus profile set default raw.apparmor=signal,`.
- **Desktop.** For a task that needs a real GUI app, `t3-sandbox-desktop` starts an XFCE desktop on X display `:1`
  (the first run installs it, about a minute) and prints the address the user opens to watch and take over;
  `t3-sandbox-desktop stop` ends it. For web pages, T3's browser is simpler. With `export DISPLAY=:1`: `scrot -o
  /tmp/screen.png`, then look at the PNG (1280x800) with your image-reading tool; `xdotool mousemove X Y click 1`,
  `xdotool type 'text'`, `xdotool key ctrl+s`. Start apps detached (`setsid -f xfce4-terminal >/dev/null 2>&1`) and
  install others with apt. Wait a second after starting it or after input before a screenshot, so the screen has
  redrawn. The user may be on the same desktop: say when you start driving it, and stop it only if you started it.
- **Durable fixes go upstream.** The sandbox is built by https://github.com/abdulrahman-aj/t3-sandbox: provisioning
  in `sandbox/`, host commands in `host/`. Fix problems in the sandbox itself there, as a pull request, so a
  rebuilt sandbox keeps the fix.
