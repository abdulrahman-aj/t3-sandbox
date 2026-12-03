# Automatic updates: design

Status: proposed. Nothing here is built yet.

## Goal

Launch a sandbox and forget it. Everything inside the sandbox already updates itself nightly (apt, the agents, T3).
A new t3-sandbox release is different. It reaches an existing sandbox only when someone runs `t3-sandbox up`, which
pushes the new provisioning, the agents' note and skill, and the services into the sandbox. On Windows, upgrading
the package itself also takes a manual step: re-running the install command. So a fix such as #35's doctor check
never reaches a sandbox whose user forgets.

Decided with the maintainer:

- One setting, `T3_SANDBOX_AUTO_UPDATE`, off by default. `up` offers it once.
- With it on, a newly installed t3-sandbox reaches the sandbox overnight, without anyone running `up`. That part is
  the same on every OS.
- Installing the new version is not the same everywhere:

  | Host | What installs a new t3-sandbox |
  |---|---|
  | Windows | The nightly job, because the WSL distro belongs to t3-sandbox |
  | Arch, Debian, Ubuntu, Fedora | The user's own system upgrades, as for every other package |
  | NixOS | The user's flake update and rebuild |

  The job never runs a Linux host's package manager. The host is the user's own system, and on Arch a refresh
  without a full upgrade is the partial-upgrade state Arch warns against. So a Linux host is hands-off only as
  far as its owner keeps it upgraded.
- `doctor` reports the result, and says when a newer release is out than the one installed.

## The setting and the offer

`T3_SANDBOX_AUTO_UPDATE=1` turns it on and `0` turns it off, in the config file or the environment, like every
other setting. `up` rejects any other value before it changes anything, as it does for `T3_SANDBOX_STAY_AWAKE`.

`up` asks only when the setting is unset, stdin and stdout are terminals, and the nightly timer is installed
(`systemctl cat t3-sandbox-auto-update.timer` succeeds). A checkout installed with `make install` has no timer, so
it isn't asked. The question comes after the sign-in lines and before the pairing link, which stays last:

```
Apply new t3-sandbox versions to this sandbox automatically each night? [Y/n]
```

On Windows it reads "Update t3-sandbox and apply it to this sandbox automatically each night?".

`up` appends the answer to `${XDG_CONFIG_HOME:-~/.config}/t3-sandbox/config`, the file `bin/t3-sandbox` reads. It
creates the folder if needed and adds a newline first if the last line lacks one. A file it can't write, such as
one Home Manager manages, isn't an error: `up` prints the line to add and goes on. The answer applies to this run
either way. This is the first time `up` writes the config file, and it only appends one line, after asking.

## What `up` records on the instance

The nightly job runs as root and never reads the user's config or environment. So everything it needs lives on the
instance, as `T3_SANDBOX_STAY_AWAKE` already does. Each sandbox keeps its own values, so a second sandbox and
settings passed in the environment work.

| Key | Written by | Value |
|---|---|---|
| `user.t3-sandbox.auto-update` | `up` | `true` or `false` |
| `user.t3-sandbox.setting.agents` | `up` | The agents `up` installed |
| `user.t3-sandbox.version` | `up` and the job, after their last step succeeds | The version applied |
| `user.t3-sandbox.auto-update-error` | The job | `apply <version> <time>: <reason>`, or `distro <time>: <reason>` on Windows |
| `user.t3-sandbox.auto-update-skip` | `restore` | A version not to apply |

The other settings need no key, because their result is already on the instance: the limits and their overrides,
the VM devices and the stay-awake key. The job leaves them as they are (next sections), so a later
`t3-sandbox limits reset` or a manual `up` stays the only thing that changes them.

## The nightly job

`t3-sandbox-auto-update.service` is a oneshot root service, run by `t3-sandbox-auto-update.timer` at 03:30. That's
after the 03:00 Incus snapshot and before the sandbox's own 04:00 update. The timer is `Persistent=true`, so a
night the host was off runs after the next boot. The service has `After=incus.service network-online.target`,
`Wants=network-online.target` and `TimeoutStartSec=1h`, like the sandbox's update service. On NixOS the module
defines both units. The service's `path` lists every command the job's scripts call: Incus, bash, gawk,
util-linux for `flock`, curl for the HTTPS check, and Tailscale when the host runs it. The NixOS CI job runs the
service, so a missing one fails there.

The package's postinstall enables and starts only the timer, never the service, so a package upgrade can't kill a
running job. Its preremove disables the timer on removal only. The timer stays enabled whatever the setting, and
the job does nothing for a sandbox whose setting is off.

Each run:

1. **On Windows only, and only when some sandbox has `auto-update=true`, upgrade the distro.** With the setting
   off, which is the default, the distro is left alone. `apt-get update` then `apt-get full-upgrade`,
   non-interactive and with a lock timeout, as `sandbox/update.sh` runs them. A failure is recorded as a `distro`
   error on each such sandbox, and the next night that upgrades cleanly removes it. After the upgrade the job
   `exec`s the newly installed copy of itself, so the rest runs at the new version. The job knows it's on Windows by
   a marker that `windows/distro-setup.sh` writes. On Linux the job runs from the installed package, which only the
   user's upgrades change, so it never runs at a version older than the package.
2. **For each sandbox with `auto-update=true`**, skip it when any of these holds:
   - It's stopped. The job never starts a sandbox, so a sandbox someone stopped stays stopped and the host can
     sleep. It's applied on a later night when it's running.
   - `user.t3-sandbox.version` equals the installed version.
   - The installed version equals `auto-update-skip`.
3. **Take the per-sandbox lock** that `up` also takes, so a manual `up` and the job never overlap. It's a file in
   `/run/t3-sandbox`, a directory that the package's tmpfiles.d entry (and the NixOS module) creates as `2770
   root:incus-admin`. `/run/lock` won't do: it's `0755 root:root` on Arch, Fedora and NixOS, and where it's sticky,
   `fs.protected_regular` stops root from opening a lock file the user created. Whichever of `up` and the job
   creates the file does it with umask 007, so the other can open it too. `up` takes the lock through `as_incus`,
   since a first `up` has the group only there. A `make install` has no such directory and no job, so `up` takes no lock
   there. Inside the sandbox, provisioning and the sandbox's nightly update take one shared lock. So `up`, this
   job, `t3-sandbox update` and the 04:00 run wait for each other, which also covers a boot after a missed night,
   when both timers fire together. Today a manual `up` can already race the 04:00 run, and this lock fixes that too.
4. **Snapshot** the sandbox as `pre-<new version>` with the profile's two-week expiry, unless that snapshot already
   exists. It exists after a failed night, and keeping it keeps the state from before the first attempt, not a
   half-applied one.
5. **Apply** by running `up`'s steps as root with the recorded agents, minus the ones that need a person or the
   host user (next section).
6. **Record the outcome.** On success, set `user.t3-sandbox.version`. On failure, set `auto-update-error`. A failed
   sandbox is tried again the next night, because its version still differs.

## The apply

| Step of `up` | In the job |
|---|---|
| Host setup (`setup.sh`, needs sudo) | Skipped. Fails if the bridge is missing |
| `create.sh` | Runs with the recorded agents, leaving the limits as they are |
| Limits, VMs, stay-awake | Skipped: their result is already on the instance. A release that changes these steps reaches the sandbox at its next manual `up` |
| `connect.sh`: Tailscale | Runs if the sandbox is logged in and tagged. Otherwise it fails with "needs `t3-sandbox up`", because tagging takes a login (`--force-reauth`), which would wait for a person |
| `connect.sh`: isolation check, skills, `t3 up`, Serve, HTTPS check | Run |
| `connect.sh`: GitHub token, Git identity, agent-config | Skipped. The sandbox keeps what the last `up` gave it. These read the host user's keyring and Git config, which a root service can't. The agent-config is the user's own, and `up` reinstalls it |
| Sign-ins, the offer, the pairing link | Skipped |

The skipped steps all come from the host user. So the job needs no owner, no switch to that user and none of the
user's environment.

`t3 up` restarts T3 when remote access had drifted from the settings `up` gives it. A restart stops running agent
turns, as the sandbox's nightly `t3 update` already can.

## Rolling back

`t3-sandbox restore pre-0.2.2` restores the sandbox, and with it the instance keys as they were before the apply.
Left there, the next night would apply 0.2.2 again. So when the snapshot's name is `pre-<version>`, `restore` also
sets `auto-update-skip` to that version. The job then leaves the sandbox alone until a newer version is installed,
or until the user runs `up`, which applies the installed version on purpose and clears the skip. Setting
`T3_SANDBOX_AUTO_UPDATE=0` takes effect with the next `up`, but that would apply 0.2.2. The skip turns the update
off for that version alone without applying it.

## Reporting

`doctor` gains one line. Its state comes from the keys, not from the job clearing them. An `apply` error for a
version the sandbox has since reached is ignored, so a successful manual `up` clears the failure. A `distro` error
shows until a run upgrades the distro cleanly: the next night, or one started by hand with doctor's fix. Fixes carry the
`${fix}` prefix (`T3_SANDBOX_NAME=…`), like doctor's other fixes.

| State | Line |
|---|---|
| Off | `info  Auto-update is off  ->  T3_SANDBOX_AUTO_UPDATE=1 in your config, then t3-sandbox up` |
| On, the sandbox runs the installed version | `ok    Auto-update is on; the sandbox runs 0.2.2` |
| On, waiting for tonight or for the sandbox to run | `info  Auto-update applies 0.2.2 tonight` |
| On, the last try at the installed version failed | `FAIL  Auto-update couldn't apply 0.2.2 on 2026-12-05: <reason>  ->  t3-sandbox up` |
| On, the installed version is skipped | `info  Auto-update skips 0.2.2, which you rolled back  ->  t3-sandbox up applies it` |
| On Windows, the last distro upgrade failed | `FAIL  Auto-update couldn't upgrade the distro on 2026-12-05: <reason>  ->  sudo systemctl start t3-sandbox-auto-update.service` |
| On, the timer is installed but not enabled | `FAIL  Auto-update is on, but its timer isn't enabled  ->  sudo systemctl enable --now t3-sandbox-auto-update.timer` |
| On, no timer is installed (`make install`, or NixOS without the module) | `FAIL  Auto-update is on, but nothing runs it  ->  install t3-sandbox's package or NixOS module, or set T3_SANDBOX_AUTO_UPDATE=0` |

A failure fails `doctor`, as a stalled nightly update does.

Whatever the setting, `doctor` also asks GitHub for the latest release, with a timeout of a few seconds, and prints
nothing about it when GitHub can't be reached. When the release is newer than the installed package:

```
info  t3-sandbox 0.2.3 is out; this host has 0.2.2  ->  upgrade your system's packages
```

The fix reads "run the install command again" on Windows and "update the t3-sandbox flake input, then rebuild" on
NixOS. It's `info`, not `FAIL`, because a release a day old isn't a fault.

## Not covered

- **Windows-side files.** `keep-running.ps1` and the `t3-sandbox` command live in `%LOCALAPPDATA%`, outside the
  distro, so apt doesn't update them. Re-running the install command does. They change rarely, so this design
  leaves them out.
- **The host's other packages**, Incus included, on Linux. They stay with the user's own upgrades.

## Tests

In `test/host-setup.sh`, on all five distros:

- **The offer.** In a pty with the setting unset, answering `y` turns the instance key on and appends the setting
  to a config file that lacked a final newline, and the next `up` doesn't ask. Without a terminal, `up` doesn't ask
  and the key is off. An invalid value fails before `up` changes anything.
- **A no-op night.** With the recorded version equal to the installed one, the job takes no snapshot and applies
  nothing.
- **A failed night, then a retry.** With an older recorded version, the job takes `pre-<version>` and fails at
  Tailscale, because the test sandbox never logs in. `doctor` then fails with the fix. A second run fails the same
  way, with no snapshot error and still one `pre-` snapshot.
- **A stopped sandbox** stays stopped and unapplied.
- **Rolling back.** Restoring `pre-<version>` sets the skip, and the next run leaves the sandbox alone.
- **Doctor after a manual fix.** With the error naming the version the sandbox now records, `doctor` passes.
- **Limits survive.** After `t3-sandbox limits reset` with a changed setting, a job run leaves the new limits.

The success path through `connect.sh` needs a real tailnet, like the rest of `connect.sh`, so the fresh-setup
walkthroughs check it.

The lock test runs `up` as a non-root user in `incus-admin`, since the rest of the test runs as root and would hide
permission problems between the user and the job. The Windows step runs on the Debian job, with the Windows marker
written: the job upgrades the packages, then re-runs itself. The Windows workflow installs the published package,
so it can't test a PR's version of the job.
