# Working on t3-sandbox

Rules for agents changing this repo. The README covers building, testing and releasing.

- **Scope.** A sandbox for a T3 server, nothing else. Hermes is out of scope (see TODO.md).
- **Keep it small.** This repo replaced agent-vm, a 26k-line VM project. Don't bring back its guards, updaters or
  credential round-tripping.
- **T3 stays on loopback.** Tailscale Serve publishes it over HTTPS, because T3 won't pair over plain http. Nothing
  else may expose port 3773.
- **Agent CLIs come from mise.** All of them, including the ones T3 can install itself, so one tool installs and
  upgrades every agent. T3 detects and upgrades mise installs.
- **Same PATH everywhere.** Every way into the sandbox (login and interactive shells, the systemd user manager and so
  T3, `incus exec`) gets the same PATH from `sandbox/path.sh`. A new way in sources it too and joins the shells
  `test/sandbox.sh` checks.
- **No AUR.** Arch ships through the signed pacman repo on GitHub Releases. Don't publish to the AUR or suggest it.
- **Test in CI.** GitHub downloads reach the maintainer's network at about 1 MB/s, so run host tests in CI rather
  than locally with `make test-host`.
- **Deferred decisions go in TODO.md,** each with the reason it was deferred.
