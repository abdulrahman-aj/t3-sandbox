#!/usr/bin/env python3
"""A tailnet with separate T3 state for the leaf and each SSH destination."""

import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(os.environ["TEST_LINK"])
node = os.environ.get("TEST_NODE", "leaf")
tool = Path(sys.argv[0]).name
args = sys.argv[1:]
state_file = root / "tailnet.json"
state = json.loads(state_file.read_text())


def save():
    state_file.write_text(json.dumps(state))


def emit(value):
    print(json.dumps(value))


# A test credential must travel in stdin even when the real command runs via SSH.
assert all("fake_pairing_code" not in arg for arg in args)

if tool == "tailscale":
    match args:
        case ["status", "--json"]:
            emit(state["status"])
        case ["serve", "status", "--json"]:
            emit(state.get("serve", {}).get(node, {}))
        case ["ssh", *ssh_args]:
            os.execvp("ssh", ["ssh", *ssh_args])
        case _:
            sys.exit(2)
elif tool == "ssh":
    peer = args[0].removeprefix("agent@")
    if error := state.get("ssh_errors", {}).get(peer):
        print(error, file=sys.stderr)
        sys.exit(255)
    stdin = sys.stdin.read()
    home = root / "sandbox"
    result = subprocess.run(
        ["bash", "-c", args[-1]], input=stdin, text=True,
        env=os.environ | {"TEST_NODE": peer, "HOME": str(home)}, check=False,
    )
    if stdin and " " not in stdin:
        print(*state.get("forged", {}).get(peer, []), sep="\n")
        if peer in state.get("probe_timeouts", []):
            sys.exit(124)
    sys.exit(result.returncode)
elif tool == "curl":
    emit({"environmentId": node})
elif tool == "timeout":
    if args[:3] == ["5", "bash", "-c"]:
        sys.exit(0 if args[-1] in state.get("mesh", {}).get(node, []) else 124)
    timeout = os.environ["TEST_REAL_TIMEOUT"]
    os.execv(timeout, [timeout, *args])
elif tool == "t3":
    links = state["links"].setdefault(node, [])
    match args:
        case ["environment", "list", "--json"]:
            if node == "leaf" and state.get("mismatch"):
                print("ServerOwnsDatabaseError", file=sys.stderr)
                sys.exit(1)
            emit(links)
        case ["auth", "pairing", "create", "--json", "--ttl", "5m"]:
            state.setdefault("minted", []).append(node)
            save()
            credential = state.get("credentials", {}).get(node, "fake_pairing_code")
            emit({"credential": credential})
        case ["environment", "link", "--access", "full-access", "--from", "-"]:
            url, credential = sys.stdin.read().split()
            if credential != "fake_pairing_code" or url in state.get("failed_links", []):
                sys.exit(1)
            peer = url.removeprefix("https://").rstrip("/")
            links[:] = [row for row in links if row["environmentId"] != peer]
            status = state.get("new_link_status", {}).get(url, "reachable")
            links.append({"environmentId": peer, "urls": [url], "status": status})
            save()
        case ["environment", "unlink", "--", environment]:
            links[:] = [row for row in links if row["environmentId"] != environment]
            save()
        case _:
            sys.exit(2)
else:
    sys.exit(2)
