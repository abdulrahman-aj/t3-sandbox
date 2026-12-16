#!/usr/bin/env python3
"""Behavior tests for sandbox/heavy/heavy: real processes and exit codes."""

import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import signal
import socket
import subprocess
import tempfile
import time
import unittest

HERE = Path(__file__).resolve().parent
HEAVY = str(HERE.parent / "sandbox/heavy/heavy")
FAKE_SSH = str(HERE / "fake-ssh")
FAILED = 255
SUFFIX = "example.ts.net"
PEER_A = f"peer-a.{SUFFIX}"


WORKER_TAGS = ["tag:t3-sandbox", "tag:t3-sandbox-worker"]
SLOTS = max(1, min(3, len(os.sched_getaffinity(0)) // 8))  # 32 GiB fixture, real CPU affinity
GIB = 1024 ** 3


def stage_dir(peer_home, root):
    mid = Path("/etc/machine-id")
    host_id = mid.read_text().strip() if mid.is_file() else ""
    sid = hashlib.sha256(f"{host_id or socket.gethostname()}\0{Path(root).resolve()}".encode()).hexdigest()[:12]
    return Path(peer_home) / ".cache/heavy/work" / sid


def alive(pid):
    try:
        return Path(f"/proc/{pid}/stat").read_text().rpartition(")")[2].split()[0] not in ("Z", "X")
    except OSError:
        return False


class HeavyTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root_tmp = Path(self.tmp.name)
        self.home = self.root_tmp / "local"
        self.peers_dir = self.root_tmp / "peers"
        self.bin_dir = self.root_tmp / "bin"
        self.repo = self.home / "repo"
        self.remote_home = self.make_peer(PEER_A)
        for d in (self.repo, self.bin_dir):
            d.mkdir(parents=True)
        self.remote_tree = stage_dir(self.remote_home, self.repo) / "tree"
        self.proc = self.root_tmp / "proc"
        self.groups = self.root_tmp / "groups"
        self.write("meminfo", "MemTotal: 33554432 kB\n", root=self.proc)
        self.write("self/cgroup", "0::/user.slice/session.scope\n", root=self.proc)
        self.set_memory_limits("max", "max", "max")
        self.ts_json = self.root_tmp / "tailscale.json"
        fake_ts = self.bin_dir / "tailscale"
        fake_ts.write_text(
            '#!/usr/bin/env bash\n'
            'if [[ -f "$HOME/.tailscale-status" ]]; then cat "$HOME/.tailscale-status"; '
            f'else cat "{self.ts_json}"; fi\n'
            'if [[ -f "$HOME/.tailscale-fails" ]]; then exit 1; fi\n'
        )
        fake_ts.chmod(0o755)
        self.set_peers((PEER_A, True, "linux"))
        self.git("init", "-q")
        self.write("tracked.txt", "first\n")
        self.git("add", ".")
        self.git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init")
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith(("HEAVY_", "AGENT_HEAVY")) and k != "T3_SANDBOX"}
        self.env.update(LOGNAME="fixture-user", HOME=str(self.home), PATH=f"{self.bin_dir}:{self.env.get('PATH', '')}",
                        HEAVY_PROC_ROOT=str(self.proc), HEAVY_CGROUP_ROOT=str(self.groups),
                        HEAVY_LOCK_DIR=str(self.root_tmp / "locks"),
                        HEAVY_SSH=FAKE_SSH, HEAVY_FAKE_PEERS=str(self.peers_dir))
        self.procs = []

    def tearDown(self):
        for p in self.procs:
            if p.poll() is None:
                p.kill()
                p.wait()
        self.tmp.cleanup()

    def set_memory_limits(self, root, ancestor, leaf):
        for group, limit in (("", root), ("user.slice", ancestor), ("user.slice/session.scope", leaf)):
            self.write(f"{group}/memory.max".lstrip("/"), f"{limit}\n", root=self.groups)

    def set_worker_status(self, home):
        self.write(".tailscale-status",
                   json.dumps({"BackendState": "Running", "Self": {"Tags": WORKER_TAGS}}), root=home)

    def set_peers(self, *specs):
        peers = {}
        for i, spec in enumerate(specs):
            dns, online, os_name = spec[:3]
            tags = spec[3] if len(spec) > 3 else WORKER_TAGS
            full = dns if "." in dns else f"{dns}.{SUFFIX}"
            peers[f"k{i}"] = {"HostName": full.split(".")[0], "DNSName": f"{full}.",
                              "OS": os_name, "Online": online, "Tags": tags, "UserID": 999}
        for peer in peers.values():
            if peer["Tags"] == []:
                peer.pop("Tags")
                peer["UserID"] = 100
        self.ts_json.write_text(json.dumps({"BackendState": "Running", "MagicDNSSuffix": SUFFIX,
                                            "Self": {"UserID": 100}, "Peer": peers}))

    def make_peer(self, host):
        home = self.peers_dir / (host if "." in host or ":" in host else f"{host}.{SUFFIX}")
        # The peer's login shell may have lost the fake tools when /etc/profile reset PATH.
        self.write(".profile", f'export PATH={shlex.quote(str(self.bin_dir))}:"$PATH"\n', root=home)
        self.set_worker_status(home)
        return home

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.repo, check=True, capture_output=True)

    def write(self, name, text, root=None):
        p = Path(root or self.repo) / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
        return p

    def start(self, command, *flags, remote=False, cwd=None, new_session=False, **env):
        if remote:
            env.setdefault("AGENT_HEAVY_JOBS", "deny")
            env.setdefault("HEAVY_LOCK_DIR", str(self.root_tmp / "remote-locks"))
        p = subprocess.Popen([HEAVY, *flags, "--", command], cwd=cwd or self.repo,
                             env={**self.env, **env}, start_new_session=new_session,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.procs.append(p)
        return p

    def run_heavy(self, command, *flags, remote=False, cwd=None, **env):
        return self.start(command, *flags, remote=remote, cwd=cwd, **env).wait(timeout=60)

    def invoke(self, *args, **env):
        return subprocess.run([HEAVY, *args], cwd=self.repo, env={**self.env, **env},
                              capture_output=True, text=True, timeout=30)

    def wait_for(self, path, seconds=20):
        deadline = time.monotonic() + seconds
        while not Path(path).exists():
            self.assertLess(time.monotonic(), deadline, f"{path} never appeared")
            time.sleep(0.05)

    def pid_in(self, path):
        self.wait_for(path)
        return int(Path(path).read_text())

    def make_slow_ssh(self, name, hook):
        p = self.root_tmp / name
        p.write_text(f"#!/usr/bin/env bash\n{hook}\nexec {FAKE_SSH} \"$@\"\n")
        p.chmod(0o755)
        return str(p)

    # Routing

    def test_non_denying_host_and_worker_sandbox_run_locally(self):
        self.set_worker_status(self.home)
        for sandbox in ("0", "1"):
            with self.subTest(sandbox=sandbox):
                marker = f"ran-local-{sandbox}"
                command = f'test -d "$TMPDIR" && echo "$TMPDIR" > {marker}'
                self.assertEqual(self.run_heavy(command, T3_SANDBOX=sandbox), 0)
                used = Path((self.repo / marker).read_text().strip())
                self.assertEqual(used.parent, Path(self.env["HEAVY_LOCK_DIR"]))
                self.assertFalse(used.exists())
                self.assertFalse(self.remote_tree.exists())

    def test_denying_host_picks_first_eligible_worker_and_skips_other_peers(self):
        for dns in ("peer-0-off", "peer-0-win", "peer-0-non-worker", "peer-0-personal", "peer-0-ext.other.ts.net", "peer-4"):
            self.make_peer(dns)
        first = self.make_peer("peer-3")
        self.set_peers(
            ("peer-0-off", False, "linux"), ("peer-0-win", True, "windows"),
            ("peer-0-non-worker", True, "linux", WORKER_TAGS[:1]), ("peer-0-personal", True, "linux", []),
            ("peer-0-ext.other.ts.net", True, "linux"), ("peer-4", True, "linux"), ("peer-3", True, "linux"),
        )
        self.assertEqual(self.run_heavy("touch ran-remote", remote=True), 0)
        self.assertTrue((stage_dir(first, self.repo) / "tree/ran-remote").exists())
        self.assertFalse((self.repo / "ran-remote").exists())

    def test_peer_login_env_cannot_switch_a_job_into_probe_mode(self):
        with (self.remote_home / ".profile").open("a") as profile:
            profile.write("export mode=probe peer_login=1\n")
        self.assertEqual(self.run_heavy('test "$peer_login" = 1 && touch ran-remote', remote=True), 0)
        self.assertTrue((self.remote_tree / "ran-remote").exists())

    def test_fallback_requires_opt_in_for_unreachable_or_revoked_worker(self):
        for revoked in (False, True):
            peer = PEER_A if revoked else "peer-unreachable"
            marker = f"ran-fallback-{revoked}"
            self.set_peers((peer, True, "linux"))
            for flags, expected in (((), FAILED), (("--allow-local",), 0)):
                with self.subTest(revoked=revoked, flags=flags):
                    if revoked:
                        self.set_worker_status(self.remote_home)
                        self.write(".status-after-probe", json.dumps({
                            "BackendState": "Running", "Self": {"Tags": WORKER_TAGS[:1]},
                        }), root=self.remote_home)
                    command = f'touch {marker}; test -z "${{AGENT_HEAVY_JOBS:-}}"'
                    result = self.invoke(*flags, "--", command, AGENT_HEAVY_JOBS="deny")
                    self.assertEqual(result.returncode, expected, result.stderr)
                    self.assertEqual((self.repo / marker).exists(), bool(flags))
                    self.assertFalse((self.remote_tree / marker).exists())

    def test_signal_during_probe_prevents_remote_launch_and_local_fallback(self):
        probed = self.root_tmp / "probed"
        retried = self.root_tmp / "retried"
        ssh = self.make_slow_ssh(
            "signal-ssh",
            f'if [[ -e "{probed}" ]]; then touch "{retried}"; exit 0; fi\n'
            f'touch "{probed}"\nkill -TERM "$PPID"\nexit "$PROBE_STATUS"',
        )
        for status in (0, 10):
            for flags in ((), ("--allow-local",)):
                with self.subTest(probe_status=status, flags=flags):
                    probed.unlink(missing_ok=True)
                    retried.unlink(missing_ok=True)
                    rc = self.run_heavy("touch ran", *flags, remote=True, HEAVY_SSH=ssh, PROBE_STATUS=str(status))
                    self.assertEqual(rc, 128 + signal.SIGTERM)
                    self.assertTrue(probed.exists())
                    self.assertFalse(retried.exists())
                    self.assertFalse((self.repo / "ran").exists())

    def test_allow_local_does_not_rerun_a_started_remote_job(self):
        self.assertEqual(self.run_heavy("touch ran; exit 255", "--allow-local", remote=True), FAILED)
        self.assertTrue((self.remote_tree / "ran").exists())
        self.assertFalse((self.repo / "ran").exists())

    def test_sandbox_checks_fail_closed_for_local_jobs_and_remote_probes(self):
        cases = {
            "stopped": {"BackendState": "Stopped", "Self": {"Tags": WORKER_TAGS}},
            "null self": {"Self": None},
            "missing tags": {"Self": {}},
            "one tag": {"Self": {"Tags": WORKER_TAGS[:1]}},
            "only worker tag": {"Self": {"Tags": WORKER_TAGS[1:]}},
            "invalid tags": {"Self": {"Tags": " ".join(WORKER_TAGS)}},
            "invalid JSON": "{",
            "nonzero status": None,
        }
        ssh_marker = self.root_tmp / "attempted-ssh"
        ssh = self.make_slow_ssh("record-ssh", f'touch "{ssh_marker}"')
        for case, status in cases.items():
            with self.subTest(case=case):
                payload = {"Self": {"Tags": WORKER_TAGS}} if status is None else status
                content = payload if isinstance(payload, str) else json.dumps({"BackendState": "Running", **payload})
                for home in (self.home, self.remote_home):
                    self.write(".tailscale-status", content, root=home)
                    if status is None:
                        self.write(".tailscale-fails", "", root=home)
                local = self.invoke("--allow-local", "--", "touch ran", T3_SANDBOX="1",
                                    AGENT_HEAVY_JOBS="deny", HEAVY_SSH=ssh)
                self.assertEqual(local.returncode, FAILED, local.stderr)
                self.assertIn("needs a worker", local.stderr)
                self.assertFalse(ssh_marker.exists())
                self.assertFalse((self.repo / "ran").exists())
                (self.home / ".tailscale-status").unlink()
                (self.home / ".tailscale-fails").unlink(missing_ok=True)
                self.assertEqual(self.run_heavy("touch ran", remote=True), FAILED)
                self.assertFalse(self.remote_tree.exists())

    def test_worker_transport_supports_an_ipv6_only_peer(self):
        ip = "fd7a:115c:a1e0::1"
        peer_home = self.make_peer(ip)
        status = json.loads(self.ts_json.read_text())
        status["Peer"]["k0"].update(DNSName="", TailscaleIPs=[ip])
        self.ts_json.write_text(json.dumps(status))
        self.assertEqual(self.run_heavy("touch artifact", "--out", "artifact", remote=True), 0)
        self.assertTrue((stage_dir(peer_home, self.repo) / "tree/artifact").exists())
        self.assertTrue((self.repo / "artifact").exists())

    def test_local_and_remote_slots_follow_cgroup_limits(self):
        cases = [
            (15 * GIB, "max", "max", 1),
            ("max", 15 * GIB, "max", 1),
            (22 * GIB, "max", "max", min(2, SLOTS)),
            (31 * GIB, "max", 15 * GIB, 1),
            ("max", "max", "max", SLOTS),
        ]
        for root, ancestor, leaf, expected in cases:
            self.set_memory_limits(root, ancestor, leaf)
            for remote in (False, True):
                with self.subTest(root=root, ancestor=ancestor, leaf=leaf, remote=remote):
                    locks = self.root_tmp / "observed-locks"
                    result = self.invoke("--", "true", AGENT_HEAVY_JOBS="deny" if remote else "",
                                         HEAVY_LOCK_DIR=str(locks))
                    self.assertEqual(result.returncode, 0, result.stderr)
                    slot_counts = [int(count) for count in re.findall(r"slot \d+/(\d+)", result.stderr)]
                    self.assertEqual(slot_counts, [expected], result.stderr)

    # Local path

    def test_exit_status_argv_and_no_rerun_on_75(self):
        for code in (0, 3, 75, 255):
            with self.subTest(code=code):
                self.assertEqual(self.run_heavy(f"echo run >> runs-{code}; exit {code}"), code)
                self.assertEqual(len((self.repo / f"runs-{code}").read_text().splitlines()), 1)
        p = subprocess.Popen([HEAVY, "--", "touch", "my file"], cwd=self.repo, env=self.env,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.procs.append(p)
        self.assertEqual(p.wait(timeout=60), 0)
        self.assertTrue((self.repo / "my file").exists())
        self.assertEqual(self.run_heavy("touch a && touch b"), 0)
        self.assertTrue((self.repo / "b").exists())

    def test_a_job_past_the_cap_waits_for_a_slot(self):
        hold = "touch started-$N; while [ ! -e release ]; do sleep 0.05; done"
        holders = [self.start(hold.replace("$N", str(n))) for n in range(SLOTS)]
        for n in range(SLOTS):
            self.wait_for(self.repo / f"started-{n}")
        extra = self.start("touch started-extra")
        time.sleep(1.5)
        self.assertFalse((self.repo / "started-extra").exists())
        (self.repo / "release").touch()
        self.assertEqual([p.wait(timeout=30) for p in holders + [extra]], [0] * (SLOTS + 1))
        self.assertTrue((self.repo / "started-extra").exists())

    def test_unwritable_slot_lock_is_fatal_not_busy(self):
        ro_locks = self.root_tmp / "ro-locks"
        ro_locks.mkdir()
        slot1 = ro_locks / "slot-1.lock"
        slot1.touch()
        slot1.chmod(0o444)
        self.assertEqual(self.run_heavy("touch ran", HEAVY_LOCK_DIR=str(ro_locks)), FAILED)
        self.assertEqual(self.run_heavy("touch ran", remote=True, HEAVY_LOCK_DIR=str(ro_locks)), FAILED)
        self.assertFalse((self.repo / "ran").exists())

    def test_a_signal_kills_the_job_group_and_runs_cleanup(self):
        self.write(".heavy-cleanup", "touch cleaned\n")
        for signum in (signal.SIGTERM, signal.SIGINT):
            with self.subTest(signal=signum.name):
                for name in ("grandchild", "cleaned"):
                    (self.repo / name).unlink(missing_ok=True)
                proc = self.start("sleep 300 & echo $! > grandchild; wait")
                pid = self.pid_in(self.repo / "grandchild")
                proc.send_signal(signum)
                self.assertEqual(proc.wait(timeout=30), 128 + signum)
                self.assertFalse(alive(pid))
                self.assertTrue((self.repo / "cleaned").exists())

    # Remote path

    def test_remote_copy_excludes_exit_status_and_partial_output(self):
        self.write("tracked.txt", "edited\n")
        self.write("untracked.txt", "new\n")
        self.write(".heavyignore", "skip/\n")
        self.write("skip/big", "x\n")
        self.assertEqual(self.run_heavy("grep -q edited tracked.txt && test -e untracked.txt && test ! -e skip",
                                        remote=True), 0)
        for code in (0, 75, 255):
            with self.subTest(code=code):
                self.assertEqual(self.run_heavy(f"exit {code}", remote=True), code)
        self.assertEqual(self.run_heavy("printf partial; printf more >&2; exit 3", remote=True), 3)

    def test_out_copies_back_files_and_never_overwrites_git(self):
        wt = self.home / "linked"
        self.git("worktree", "add", "-q", str(wt))
        orig_git = (wt / ".git").read_text()
        job = 'mkdir -p "my dir" && touch "my dir/made file" ..dots && echo more >> tracked.txt'
        self.assertEqual(self.run_heavy(job, "--out", ".", "--out", "my dir/made file", "--out", ".git",
                                        "--out", "..", "--out", "missing", remote=True, cwd=wt), 0)
        self.assertTrue((wt / "my dir/made file").exists() and (wt / "..dots").exists())
        self.assertEqual(len((wt / "tracked.txt").read_text().splitlines()), 2)
        self.assertEqual((wt / ".git").read_text(), orig_git)

    def test_a_signal_and_group_kill_stop_remote_job_group_and_run_cleanup(self):
        self.write(".heavy-cleanup", "touch cleaned\n")
        for group_kill in (False, True):
            with self.subTest(group_kill=group_kill):
                for name in ("grandchild", "cleaned"):
                    (self.remote_tree / name).unlink(missing_ok=True)
                proc = self.start("sleep 300 & echo $! > grandchild; wait", remote=True, new_session=group_kill)
                pid = self.pid_in(self.remote_tree / "grandchild")
                (os.killpg if group_kill else os.kill)(proc.pid, signal.SIGTERM)
                self.assertEqual(proc.wait(timeout=30), 128 + signal.SIGTERM)
                self.assertFalse(alive(pid))
                self.assertTrue((self.remote_tree / "cleaned").exists())

    def test_a_grandchild_that_ignores_term_is_killed_after_grace(self):
        for kind, job, expected in [
            ("signal", "(trap '' TERM; sleep 60) & echo $! > {}; wait", 128 + signal.SIGTERM),
            ("normal", "(trap '' TERM; sleep 60) & echo $! > {}; exit 4", 4),
        ]:
            with self.subTest(kind=kind):
                remote, local = self.start(job.format(f"gr-{kind}"), remote=True), self.start(job.format(f"gl-{kind}"))
                rpid, lpid = self.pid_in(self.remote_tree / f"gr-{kind}"), self.pid_in(self.repo / f"gl-{kind}")
                if kind == "signal":
                    remote.send_signal(signal.SIGTERM)
                    local.send_signal(signal.SIGTERM)
                self.assertEqual([p.wait(timeout=40) for p in (remote, local)], [expected, expected])
                self.assertFalse(alive(rpid) or alive(lpid))

    def test_main_and_two_linked_worktrees_run_concurrently_with_isolated_refs(self):
        wt1, wt2 = self.home / "wt1", self.home / "wt2"
        self.git("worktree", "add", "-q", str(wt1))
        self.git("worktree", "add", "-q", str(wt2))
        self.write("precious", "keep\n", root=self.remote_home / "repo")
        p_main = self.start("git status --short && sleep 0.5", remote=True, cwd=self.repo)
        p_wt1 = self.start("git update-ref refs/heads/only-in-wt1 HEAD && sleep 0.5 && "
                           "git show-ref --verify refs/heads/only-in-wt1 && "
                           "! git show-ref --verify refs/heads/only-in-wt2", remote=True, cwd=wt1)
        p_wt2 = self.start("git update-ref refs/heads/only-in-wt2 HEAD && sleep 0.5 && "
                           "git show-ref --verify refs/heads/only-in-wt2 && "
                           "! git show-ref --verify refs/heads/only-in-wt1", remote=True, cwd=wt2)
        self.assertEqual([p.wait(timeout=60) for p in (p_main, p_wt1, p_wt2)], [0, 0, 0])
        self.assertTrue((self.remote_home / "repo/precious").exists())

    def test_staging_refuses_symlinked_parents_or_paths_outside_staging_root(self):
        outside = self.root_tmp / "outside"
        self.write("precious", "keep\n", root=outside)
        (self.remote_home / ".cache/heavy").mkdir(parents=True, exist_ok=True)
        work_link = self.remote_home / ".cache/heavy/work"
        work_link.symlink_to(outside)
        self.assertEqual(self.run_heavy("touch ran", remote=True), FAILED)
        self.assertTrue((outside / "precious").exists() and not (outside / "ran").exists())
        work_link.unlink()
        sdir = stage_dir(self.remote_home, self.repo)
        sdir.mkdir(parents=True, exist_ok=True)
        (sdir / "tree").symlink_to(outside)
        self.assertEqual(self.run_heavy("touch ran", remote=True), FAILED)
        self.assertTrue((outside / "precious").exists() and not (outside / "ran").exists())

    def test_queued_job_skips_peer_if_worker_tag_is_removed_while_waiting_for_slot(self):
        peer1, peer2 = self.make_peer("peer-1"), self.make_peer("peer-2")
        self.set_peers(("peer-1", True, "linux"), ("peer-2", True, "linux"))
        wt = self.home / "queued-wt"
        self.git("worktree", "add", "-q", str(wt))
        rlocks = self.root_tmp / "queued-rlocks"
        rlocks.mkdir()
        held = []
        for n in range(1, SLOTS + 1):
            f = (rlocks / f"slot-{n}.lock").open("w")
            fcntl.flock(f, fcntl.LOCK_EX)
            held.append(f)
        try:
            proc = self.start("touch ran-queued", remote=True, cwd=wt, HEAVY_LOCK_DIR=str(rlocks))
            git_file = stage_dir(peer1, wt) / "tree/.git"
            deadline = time.monotonic() + 20
            while not (git_file.exists() and ".cache/heavy/work/" in git_file.read_text()):
                self.assertLess(time.monotonic(), deadline, "queued job never reached slot wait")
                time.sleep(0.05)
            revoked = peer1 / ".revoked-status"
            revoked.write_text(json.dumps({"BackendState": "Running", "Self": {"Tags": WORKER_TAGS[:1]}}))
            revoked.replace(peer1 / ".tailscale-status")
        finally:
            for f in held:
                f.close()
        self.assertEqual(proc.wait(timeout=30), 0)
        self.assertFalse((stage_dir(peer1, wt) / "tree/ran-queued").exists())
        self.assertTrue((stage_dir(peer2, wt) / "tree/ran-queued").exists())

    def test_retry_waits_for_remote_cleanup_after_client_kill(self):
        proof, release = self.root_tmp / "cleanup-saw-marker", self.root_tmp / "release-cleanup"
        self.write("marker", "keep\n")
        self.write(".heavy-cleanup", f"touch cleanup-started\nwhile [ ! -e {release} ]; do sleep 0.05; done\n"
                                     f"test -e marker && touch {proof}\n")
        first = self.start("sleep 300 & echo $! > started; wait", remote=True)
        self.wait_for(self.remote_tree / "started")
        first.kill()
        first.wait(timeout=10)
        self.wait_for(self.remote_tree / "cleanup-started")
        (self.repo / "marker").unlink()
        retry = self.start("touch retry-ran", remote=True)
        time.sleep(1.0)
        self.assertTrue((self.remote_tree / "marker").exists() and not (self.remote_tree / "retry-ran").exists())
        release.touch()
        self.assertEqual(retry.wait(timeout=30), 0)
        self.assertTrue(proof.exists() and (self.remote_tree / "retry-ran").exists())
        self.assertFalse((self.remote_tree / "marker").exists())

    def test_cancel_during_upload_reaps_rsync_before_releasing_staging_lock(self):
        started, reaped = self.root_tmp / "up-started", self.root_tmp / "up-reaped"
        slow_ssh = self.make_slow_ssh(
            "slow-up",
            f'if [[ "$*" == *"--server"* && "$*" != *"--sender"* ]] && [ ! -e {started} ]; then '
            f'trap "" USR1; trap "sleep 0.4; touch {reaped}; exit 143" TERM; '
            f'touch {started}; while :; do sleep 0.05; done; fi',
        )
        first = self.start("touch first-ran", remote=True, HEAVY_SSH=slow_ssh)
        self.wait_for(started)
        first.send_signal(signal.SIGTERM)
        retry = self.start(f"test -e {reaped} && touch retry-ran", remote=True)
        self.assertEqual(first.wait(timeout=30), 128 + signal.SIGTERM)
        self.assertEqual(retry.wait(timeout=30), 0)
        self.assertTrue(reaped.exists() and (self.remote_tree / "retry-ran").exists())
        self.assertFalse((self.remote_tree / "first-ran").exists())

    def test_group_sigkill_during_upload_kills_rsync_so_retry_files_survive(self):
        started, release, pid_file = self.root_tmp / "gk-started", self.root_tmp / "gk-release", self.root_tmp / "gk-pid"
        self.write("old-file", "old\n")
        slow_ssh = self.make_slow_ssh(
            "slow-gk",
            f'if [[ "$*" == *"--server"* && "$*" != *"--sender"* ]]; then echo $$ > {pid_file}; touch {started}; '
            f'while [ ! -e {release} ]; do sleep 0.05; done; fi',
        )
        first = self.start("touch first-ran", remote=True, new_session=True, HEAVY_SSH=slow_ssh)
        ssh_pid = self.pid_in(pid_file)
        self.wait_for(started)
        os.killpg(first.pid, signal.SIGKILL)
        first.wait(timeout=10)
        self.assertFalse(alive(ssh_pid))
        (self.repo / "old-file").unlink()
        self.write("retry-file", "keep\n")
        release.touch()
        self.assertEqual(self.run_heavy("test -e retry-file && test ! -e old-file && touch retry-ran", remote=True), 0)
        self.assertTrue((self.remote_tree / "retry-file").exists() and (self.remote_tree / "retry-ran").exists())

    def test_sigkill_heavy_pid_only_during_upload_does_not_clobber_retry(self):
        sdir = stage_dir(self.remote_home, self.repo)
        for hold_upload_lock in (False, True):
            with self.subTest(hold_upload_lock=hold_upload_lock):
                tag = "held" if hold_upload_lock else "late"
                started, release = self.root_tmp / f"sk-{tag}-s", self.root_tmp / f"sk-{tag}-r"
                pid_file = self.root_tmp / f"sk-{tag}-p"
                self.write("old-file", "old\n")
                (self.repo / "retry-file").unlink(missing_ok=True)
                lock_cmd = f"exec 6>{sdir}/upload.lock; flock 6; " if hold_upload_lock else ""
                slow_ssh = self.make_slow_ssh(
                    f"slow-sk-{tag}",
                    f'if [[ "$*" == *"--server"* && "$*" != *"--sender"* ]]; then '
                    f'echo $$ > {pid_file}; {lock_cmd}touch {started}; '
                    f'while [ ! -e {release} ]; do sleep 0.05; done; '
                    f'exec 6>&-; fi',
                )
                first = self.start("touch first-ran", remote=True, HEAVY_SSH=slow_ssh)
                ssh_pid = self.pid_in(pid_file)
                self.wait_for(started)
                first.kill()  # SIGKILL heavy's PID only: rsync + slow_ssh survive
                first.wait(timeout=10)
                self.assertTrue(alive(ssh_pid))
                (self.repo / "old-file").unlink()
                self.write("retry-file", "keep\n")
                retry = self.start("test -e retry-file && test ! -e old-file && touch retry-ran", remote=True)
                if hold_upload_lock:
                    time.sleep(0.5)
                    self.assertIsNone(retry.poll())  # waits for surviving receiver's upload.lock
                    release.touch()
                    self.assertEqual(retry.wait(timeout=30), 0)
                else:
                    self.assertEqual(retry.wait(timeout=30), 0)
                    release.touch()  # surviving old rsync arrives late and must be rejected
                deadline = time.monotonic() + 10
                while alive(ssh_pid) and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertTrue((self.remote_tree / "retry-file").exists())
                self.assertFalse((self.remote_tree / "old-file").exists())

    def test_closed_stderr_exits_0_not_120(self):
        for remote in (False, True):
            with self.subTest(remote=remote):
                env = {**self.env}
                if remote:
                    env.update(AGENT_HEAVY_JOBS="deny", HEAVY_LOCK_DIR=str(self.root_tmp / "remote-locks"))
                p = subprocess.Popen([HEAVY, "--", "sleep 0.2"], cwd=self.repo, env=env,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
                self.procs.append(p)
                p.stderr.readline()
                p.stderr.close()
                self.assertEqual(p.wait(timeout=30), 0)

    def test_out_copy_back_holds_staging_lock_against_next_run(self):
        started, release = self.root_tmp / "cb-started", self.root_tmp / "cb-release"
        slow_ssh = self.make_slow_ssh(
            "slow-cb",
            f'if [[ "$*" == *"--sender"* ]]; then touch {started}; while [ ! -e {release} ]; do sleep 0.05; done; fi',
        )
        first = self.start("echo first-bytes > artifact", "--out", "artifact", remote=True, HEAVY_SSH=slow_ssh)
        self.wait_for(started)
        second = self.start("echo second-bytes > artifact", remote=True)
        time.sleep(1.0)
        release.touch()
        self.assertEqual([first.wait(timeout=30), second.wait(timeout=30)], [0, 0])
        self.assertEqual((self.repo / "artifact").read_text(), "first-bytes\n")
        self.assertEqual((self.remote_tree / "artifact").read_text(), "second-bytes\n")

    def test_slots_cap_by_both_ram_and_cpus(self):
        cpus = sorted(os.sched_getaffinity(0))
        if len(cpus) < 16:
            self.skipTest("needs at least 16 CPUs to exercise CPU vs RAM slot caps")
        worktrees = [self.repo]
        for i in (1, 2):
            wt = self.home / f"cap-wt-{i}"
            self.git("worktree", "add", "-q", str(wt))
            worktrees.append(wt)
        cases = [
            (32 * 1024 * 1024, cpus[:16], 2),
            (32 * 1024 * 1024, cpus[:8], 1),
            (14 * 1024 * 1024, cpus[:16], 1),
        ]
        for mem_kb, cpu_subset, expected in cases:
            proc = self.root_tmp / f"proc-{mem_kb}-{len(cpu_subset)}"
            self.write("meminfo", f"MemTotal: {mem_kb} kB\n", root=proc)
            cpu_list = ",".join(str(c) for c in cpu_subset)
            for remote in (False, True):
                with self.subTest(mem_kb=mem_kb, cpus=len(cpu_subset), remote=remote):
                    markers = self.root_tmp / f"cap-m-{mem_kb}-{len(cpu_subset)}-{remote}"
                    markers.mkdir()
                    release = markers / "release"
                    env = {**self.env, "HEAVY_PROC_ROOT": str(proc),
                           "HEAVY_LOCK_DIR": str(self.root_tmp / f"cap-locks-{mem_kb}-{len(cpu_subset)}-{remote}"),
                           # OpenMP settings must not affect the host's slot count.
                           "OMP_NUM_THREADS": "1"}
                    if remote:
                        env["AGENT_HEAVY_JOBS"] = "deny"
                    holders = []
                    for n in range(expected):
                        cmd = f'touch "{markers}/started-{n}"; while [ ! -e "{release}" ]; do sleep 0.05; done'
                        p = subprocess.Popen(["taskset", "-c", cpu_list, HEAVY, "--", cmd],
                                             cwd=worktrees[n], env=env,
                                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                        self.procs.append(p)
                        holders.append(p)
                    for n in range(expected):
                        self.wait_for(markers / f"started-{n}")
                    extra = subprocess.Popen(["taskset", "-c", cpu_list, HEAVY, "--",
                                              f'touch "{markers}/started-extra"'],
                                             cwd=worktrees[expected], env=env,
                                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    self.procs.append(extra)
                    time.sleep(1.5)
                    self.assertFalse((markers / "started-extra").exists())
                    release.touch()
                    self.assertEqual([p.wait(timeout=30) for p in [*holders, extra]], [0] * (expected + 1))
                    self.assertTrue((markers / "started-extra").exists())

    def test_private_tmpdir_is_used_and_removed_on_exit_failure_and_signal(self):
        outside = self.root_tmp / "precious-outside"
        outside.write_text("keep\n")
        outside.chmod(0o400)
        for remote in (False, True):
            for code in (0, 7):
                # Match the short default lock root even when heavy itself runs this suite.
                with self.subTest(remote=remote, code=code), tempfile.TemporaryDirectory(dir="/tmp") as locks:
                    record = self.root_tmp / f"tmpdir-{remote}-{code}"
                    cmd = (
                        f'printf "%s" "$TMPDIR" > "{record}"; '
                        'test "$TMPDIR" = "$TMP" && test "$TMPDIR" = "$TEMP" && test "$TMPDIR" = "$TEMPDIR" || exit 99; '
                        'mkdir -p "$TMPDIR/ro/sub" && printf x > "$TMPDIR/ro/sub/file" && '
                        f'ln -s "{outside}" "$TMPDIR/link" && '
                        'chmod 400 "$TMPDIR/ro/sub/file" && chmod 500 "$TMPDIR/ro/sub" "$TMPDIR/ro"; '
                        # Confirm an AF_UNIX socket under nix-shell + pytest tmp_path fits in 107 bytes.
                        'python3 -c \'import getpass, os, pathlib, socket; '
                        'd = pathlib.Path(os.environ["TMPDIR"]) / "nix-shell.XXXXXX" / f"pytest-of-{getpass.getuser()}" / "pytest-0" / "test_unix_socket0"; '
                        'd.mkdir(parents=True); s = socket.socket(socket.AF_UNIX); s.bind(str(d / "s")); s.close()\' || exit 98; '
                        f'exit {code}'
                    )
                    self.assertEqual(self.run_heavy(cmd, remote=remote, HEAVY_LOCK_DIR=locks), code)
                    used = Path(record.read_text())
                    self.assertEqual(used.parent, Path(locks))
                    self.assertFalse(used.exists())
                    self.assertTrue(outside.exists())
                    self.assertEqual(outside.stat().st_mode & 0o777, 0o400)
            with self.subTest(remote=remote, signal="SIGTERM"):
                record = self.root_tmp / f"tmpdir-{remote}-sig"
                ready = self.root_tmp / f"tmpdir-{remote}-ready"
                cmd = f'printf "%s" "$TMPDIR" > "{record}"; touch "$TMPDIR/leak" "{ready}"; sleep 300'
                proc = self.start(cmd, remote=remote)
                self.wait_for(ready)
                used = Path(record.read_text())
                self.assertTrue((used / "leak").exists())
                proc.send_signal(signal.SIGTERM)
                self.assertEqual(proc.wait(timeout=30), 128 + signal.SIGTERM)
                self.assertFalse(used.exists())
        # Client SIGKILL on a remote run: peer cleans its own temp dir without needing a follow-up run.
        record = self.root_tmp / "tmpdir-remote-sigkill"
        ready = self.root_tmp / "tmpdir-remote-sigkill-ready"
        proc = self.start(f'printf "%s" "$TMPDIR" > "{record}"; touch "$TMPDIR/leak" "{ready}"; sleep 300',
                          remote=True)
        self.wait_for(ready)
        used = Path(record.read_text())
        proc.kill()
        proc.wait(timeout=10)
        deadline = time.monotonic() + 20
        while used.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertFalse(used.exists(), "peer did not remove job TMPDIR after client SIGKILL")
        # Client SIGKILL on a local run: surviving job keeps its TMPDIR until it exits, then next run sweeps it.
        lrecord = self.root_tmp / "tmpdir-local-sigkill"
        lready = self.root_tmp / "tmpdir-local-sigkill-ready"
        lrelease = self.root_tmp / "tmpdir-local-sigkill-release"
        lpid_file = self.root_tmp / "tmpdir-local-sigkill-pid"
        lproc = self.start(
            f'echo $$ > "{lpid_file}"; printf "%s" "$TMPDIR" > "{lrecord}"; '
            f'touch "$TMPDIR/live" "{lready}"; while [ ! -e "{lrelease}" ]; do sleep 0.05; done',
            remote=False,
        )
        self.wait_for(lready)
        lused = Path(lrecord.read_text())
        lpid = self.pid_in(lpid_file)
        lproc.kill()
        lproc.wait(timeout=10)
        # While the orphaned job is still running, another local heavy run must not delete its TMPDIR.
        self.assertEqual(self.run_heavy("true", remote=False), 0)
        self.assertTrue((lused / "live").exists())
        lrelease.touch()
        deadline = time.monotonic() + 10
        while alive(lpid) and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertFalse(alive(lpid))
        # Once the orphaned job has exited, the next local heavy run sweeps its stale TMPDIR and lock.
        self.assertEqual(self.run_heavy("true", remote=False), 0)
        self.assertFalse(lused.exists())
        self.assertFalse(Path(f"{lused}.lock").exists())
        # Symlink at peer job tmp is refused without touching its target.
        remote_locks = self.root_tmp / "remote-locks"
        outside_dir = self.root_tmp / "outside-tmp-target"
        self.write("precious", "keep\n", root=outside_dir)
        remote_locks.mkdir(parents=True, exist_ok=True)
        (remote_locks / "r-1").symlink_to(outside_dir)
        self.assertEqual(self.run_heavy("touch ran", remote=True), FAILED)
        self.assertTrue((outside_dir / "precious").exists() and not (outside_dir / "ran").exists())
        outside.chmod(0o600)

    def test_gitignored_files_are_not_uploaded_and_stale_peer_copies_are_cleared(self):
        self.write(".gitignore", ".venv/\nout/\n*.pyc\nweird*\nhas\\\\slash\nkeep-dir/*\n!keep-dir/wanted.txt\npeer-cache/\n.env\n")
        self.write(".heavyignore", "/peer-cache/\n+ /.env\n")
        self.write(".venv/bin/pytest", "#!/nonexistent/python\n")
        self.write("out/tracked.txt", "keep\n")
        self.write("out/ignored.txt", "skip\n")
        self.write("stale.pyc", "skip\n")
        self.write("weird [1]*?/a", "skip\n")
        self.write("has\\slash", "skip\n")
        self.write("keep-dir/ignored.txt", "skip\n")
        self.write("keep-dir/wanted.txt", "keep\n")
        self.write("untracked.txt", "new\n")
        self.write("peer-cache/local-copy", "skip\n")
        self.write(".env", "SECRET=1\n")
        self.git("add", ".gitignore", ".heavyignore")
        self.git("add", "-f", "out/tracked.txt")
        self.git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "ignores")
        # Simulate a stale .venv left on the peer from before this fix, and a .heavyignore cache to protect.
        self.write(".venv/bin/stale", "old\n", root=self.remote_tree)
        self.write("peer-cache/kept", "peer\n", root=self.remote_tree)
        self.assertEqual(self.run_heavy("true", remote=True), 0)
        for present in ("tracked.txt", "untracked.txt", "out/tracked.txt", "keep-dir/wanted.txt", "peer-cache/kept", ".env"):
            self.assertTrue((self.remote_tree / present).exists(), f"expected {present} on peer")
        for absent in (".venv", "out/ignored.txt", "stale.pyc", "weird [1]*?", "has\\slash",
                       "keep-dir/ignored.txt", "peer-cache/local-copy"):
            self.assertFalse((self.remote_tree / absent).exists(), f"unexpected {absent} on peer")
        # Linked worktrees also skip their own gitignored .venv.
        wt = self.home / "wt-venv"
        self.git("worktree", "add", "-q", str(wt))
        self.write(".venv/bin/pytest", "#!/nonexistent/python\n", root=wt)
        self.write("wt-new.txt", "ok\n", root=wt)
        wt_remote = stage_dir(self.remote_home, wt) / "tree"
        self.assertEqual(self.run_heavy("test ! -e .venv && test -e wt-new.txt", remote=True, cwd=wt), 0)
        self.assertFalse((wt_remote / ".venv").exists())
        self.assertTrue((wt_remote / "wt-new.txt").exists())


if __name__ == "__main__":
    unittest.main()
