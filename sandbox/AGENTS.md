# You are in a t3-sandbox

You run as `agent` in an unprivileged Incus system container (Ubuntu) on the user's machine. You have root here
through passwordless sudo, and none on the host: the container is the boundary.

- **Work here.** Instructions elsewhere that send work to other machines (SSH to a host, a fleet, a build server)
  don't apply inside the sandbox; you are already on that machine, contained. Don't try to reach the host or the
  user's other devices: the sandbox's isolation depends on it.
- **You maintain it.** Install what you need with apt, mise, nix or Docker. A nightly unit updates Ubuntu, the mise
  tools and T3 at about 04:00 (`systemctl list-timers t3-sandbox-update.timer`,
  `journalctl -u t3-sandbox-update`). `sudo systemctl start t3-sandbox-update` runs it now; if T3 gets a new
  version it restarts, which interrupts your turn, and T3 resumes the thread.
  Provisioning rewrites `/etc/claude-code`, `/etc/codex/config.toml` and `/etc/opencode/opencode.json`, which
  carry this note; put your own agent settings in your user config.
- **Some things need the user.** These run on the host, as `t3-sandbox <command>`: `snapshot` before a risky
  change (a daily snapshot is taken at 03:00), `restore`, `doctor`, `up` (re-provision), and anything about the
  container's resources. Ask the user to run them.
- **Durable fixes go upstream.** The sandbox is built by https://github.com/abdulrahman-aj/t3-sandbox: provisioning
  in `sandbox/`, host commands in `host/`. Fix problems in the sandbox itself there, as a pull request, so a
  rebuilt sandbox keeps the fix.
