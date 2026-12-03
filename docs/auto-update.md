# Automatic updates: design

Status: proposed. Nothing here is built yet.

## Goal

Launch a sandbox and forget it. Today everything inside the sandbox updates itself nightly (apt, the agents, T3),
but a new t3-sandbox release reaches an existing sandbox only after two manual steps: upgrading the host's
`t3-sandbox` package, then running `t3-sandbox up`, which pushes the new provisioning, the agents' note and skill,
and the services into the sandbox. On Windows, nothing upgrades the package at all. So fixes such as #35's doctor
check never reach a sandbox whose user forgets.

Decided with the maintainer:

- One setting, `T3_SANDBOX_AUTO_UPDATE`, that behaves the same on every OS.
- Off by default. `up` offers it once.
- When on, each night: upgrade only the `t3-sandbox` package, apply it to the sandbox if its version changed, and
  report the result in `doctor`.

## The setting and the offer

`T3_SANDBOX_AUTO_UPDATE=1` turns it on and `0` turns it off, in the config file or the environment, like every
other setting. When it's unset and `up` runs in a terminal, `up` asks once, after the sign-in lines and before the
pairing link, which stays last:

```
Update t3-sandbox automatically each night? [Y/n]
```

and appends the answer to `~/.config/t3-sandbox/config`, so it's never asked again and the user can see and change
it there. `up` without a terminal (a script, CI) doesn't ask and leaves it off. This is the first time `up` writes
the config file; it only appends one line, and only after asking.

The nightly job runs as root and can't read the user's config, so `up` also copies the setting onto the
instance, as it does for `T3_SANDBOX_STAY_AWAKE` (`user.t3-sandbox.auto-update`), together with the user who owns
the sandbox (`user.t3-sandbox.owner`) and the version that last applied (`user.t3-sandbox.version`).

## The nightly job

A system timer, `t3-sandbox-auto-update.timer`, which the package installs and enables beside the stay-awake
service (on NixOS, the module defines it). At 03:15, after the 03:00 Incus snapshot and before the sandbox's own
04:00 update. `Persistent=true`, so a night the host was off runs after the next boot. For each sandbox whose
instance says `auto-update=true`:

1. **Upgrade the package**, once per night and only this package: `apt-get install --only-upgrade t3-sandbox`,
   `dnf upgrade t3-sandbox` or `pacman -S --needed t3-sandbox`. It's architecture-independent shell scripts whose
   dependencies don't pin versions, so upgrading it alone is safe on Arch too. On NixOS the user's config pins the
   package and only `nixos-rebuild` changes it, so this step is the user's rebuild there.
2. **Snapshot**, named `pre-update-<version>` with the profile's two-week expiry, so the rollback doesn't depend
   on the host having been on at 03:00.
3. **Apply**: if the installed version differs from `user.t3-sandbox.version`, run `t3-sandbox up --unattended`
   as the owner. Windows needs no separate path: its distro runs systemd, so the timer in the `.deb` does all of
   this inside the distro.
4. **Record** the outcome on the instance (`user.t3-sandbox.auto-update-result`: version, time, and the error if
   any) for `doctor`.

## `up --unattended`

The steps of `up` that need no person, in the same order, failing instead of waiting where `up` would ask:

| Step of `up` | Unattended |
|---|---|
| Host setup (`setup.sh`, needs sudo) | Skipped; fails if the bridge is missing |
| `create.sh` (push `sandbox/`, provision) | Runs |
| VMs, stay-awake, limits | Run |
| `connect.sh`: Tailscale | Runs if logged in; fails with "Tailscale needs a login" otherwise |
| `connect.sh`: GitHub token, agent-config, skills, `t3 up`, Serve, HTTPS check | Run |
| Sign-ins (copy the OpenCode Go key, print hints) | Skipped: the key was copied by the first `up` |
| Pairing link, the offer above | Skipped |

T3 restarts only if `t3 up` finds a new version, as the nightly update already does: a running agent turn is
interrupted and T3 resumes the thread.

## Reporting

`doctor` gains one line:

- `ok    Auto-update applied 0.2.2 on 2026-12-05`
- `FAIL  Auto-update couldn't apply 0.2.2 on 2026-12-05: Tailscale needs a login  ->  t3-sandbox up`
- `info  Auto-update is off  ->  T3_SANDBOX_AUTO_UPDATE=1, then t3-sandbox up`

A failure fails `doctor`, like a stalled nightly update. The rollback is `t3-sandbox restore pre-update-<version>`.

## Not covered

- **Windows-side files.** `keep-running.ps1` and the `t3-sandbox` command live in `%LOCALAPPDATA%`, outside the
  distro, so apt doesn't update them; re-running the install command does. They change rarely, so this design
  leaves them out; `doctor` could later report when they're older than the package.
- **The host's other packages**, Incus included. Those stay with the user's own upgrades.

## Tests

In `test/host-setup.sh`, on all five distros, with auto-update on and `user.t3-sandbox.version` set to an older
version: start the service, then check that the package step succeeds when the package is already the newest, a
`pre-update-` snapshot exists, and the result was recorded. The test sandbox never logs in to Tailscale, so there
`up --unattended` fails at `connect.sh`, and `doctor` must report that failure with its fix: this checks the
failure path and everything before `connect.sh`. The success path through `connect.sh` needs a real tailnet, like
the rest of `connect.sh`, so the fresh-setup walkthroughs check it.
