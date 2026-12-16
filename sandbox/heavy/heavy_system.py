"""Host checks shared by the local runner and the streamed SSH runner."""

import json
import os
from pathlib import Path
import subprocess
import sys

WORKER_TAGS = {"tag:t3-sandbox", "tag:t3-sandbox-worker"}
STATUS_TIMEOUT = 5
GIB = 1024 ** 3


def tailscale_status():
    try:
        result = subprocess.run(["tailscale", "status", "--json"], stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=STATUS_TIMEOUT, check=True)
        status = json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return {}
    return status if isinstance(status, dict) and status.get("BackendState") == "Running" else {}


def has_worker_tags(node):
    tags = node.get("Tags") if isinstance(node, dict) else None
    return isinstance(tags, list) and all(tag in tags for tag in WORKER_TAGS)


def sandbox_is_worker():
    return has_worker_tags(tailscale_status().get("Self"))


def host_slots():
    """Allow 10 GiB and 8 CPUs per parallel build or VM, including headroom."""
    proc = Path(os.environ.get("HEAVY_PROC_ROOT", "/proc"))
    root = Path(os.environ.get("HEAVY_CGROUP_ROOT", "/sys/fs/cgroup"))
    try:
        meminfo = (proc / "meminfo").read_text().splitlines()
        total = next(int(line.split()[1]) * 1024 for line in meminfo if line.startswith("MemTotal:"))
    except (OSError, StopIteration, ValueError, IndexError):
        return 1
    try:
        groups = (proc / "self/cgroup").read_text().splitlines()
    except OSError:
        groups = []
    group = next((Path(line[3:]) for line in groups if line.startswith("0::")), None)
    if group is not None and group.is_absolute() and ".." not in group.parts:
        # An SSH session's leaf and user slices may be unlimited while the container root is capped.
        for ancestor in (group, *group.parents):
            try:
                limit = (root / ancestor.relative_to("/").as_posix() / "memory.max").read_text().strip()
                if limit.isascii() and limit.isdecimal():
                    total = min(total, int(limit))
            except OSError:
                continue
    try:
        cpus = len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        cpus = os.cpu_count() or 1
    return max(1, min(total // (10 * GIB), cpus // 8))


if __name__ == "__main__":
    if sys.argv[1] == "worker":
        sys.exit(0 if sandbox_is_worker() else 1)
    if sys.argv[1] == "slots":
        print(host_slots())
