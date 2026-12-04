"""Check host/tailnet-policy.md's snippets against its own policy tests.

Tailscale runs the "tests" when the user saves the policy; this runs them
here first, on a small model of Tailscale's rules, so the snippets the user
pastes can't contradict each other. The model knows two kinds of device:
YOUR_LOGIN's (a member's device) and one tagged tag:t3-sandbox. It checks
the base policy and the base policy with the mesh section, each in its grants
and its acls form, plus what must hold however the snippets change: the
sandbox never reaches another sandbox's SSH or desktop, and you reach both
T3 and the desktop. Usage: tailnet-policy.py POLICY_MD
"""

import json
import re
import sys

ME, TAG = "YOUR_LOGIN", "tag:t3-sandbox"
# Which selectors each kind of device matches.
MATCHES = {ME: {ME, "autogroup:member", "*"}, TAG: {TAG, "*"}}


def snippets(text):
    """Each section's JSON object lines, parsed: base first, then by heading."""
    sections, name = {"base": []}, "base"
    for line in text.splitlines():
        if line.startswith("## "):
            name = "mesh" if "MESH" in line else "ssh" if "SSH" in line else line
            sections[name] = []
        elif re.match(r'\s+\{"(src|action)"', line):
            sections[name].append(json.loads(line.strip().rstrip(",")))
    return sections


def rules(objs, form):
    """(source selectors, destination selector, port) for each rule of FORM."""
    out = []
    for o in objs:
        if form == "grants" and "ip" in o:
            out += [(set(o["src"]), d, int(p.split(":")[1])) for d in o["dst"] for p in o["ip"]]
        elif form == "acls" and o.get("action") == "accept" and "users" not in o:
            out += [(set(o["src"]), d.rsplit(":", 1)[0], int(d.rsplit(":", 1)[1])) for d in o["dst"]]
    return out


def reaches(rs, src, dst, port):
    return any(MATCHES[src] & s and dst in MATCHES and d in MATCHES[dst] and p == port for s, d, p in rs)


def run_tests(rs, tests, label):
    failed = []
    for t in tests:
        for want, key in ((True, "accept"), (False, "deny")):
            for target in t.get(key, []):
                dst, port = target.rsplit(":", 1)
                if reaches(rs, t["src"], dst, int(port)) != want:
                    failed.append(f"{label}: {t['src']} -> {target} should be {'allowed' if want else 'denied'}")
    return failed


def main():
    sec = snippets(open(sys.argv[1]).read())
    base_tests = [o for o in sec["base"] if "proto" in o]
    mesh_tests = [o for o in sec["mesh"] if "proto" in o]
    # The mesh section replaces the base test that denies sandboxes each
    # other's T3, as its text says.
    replaced = [t for t in base_tests if t.get("deny") == [f"{TAG}:443"]]
    failed = [] if len(replaced) == 1 else ["the base policy has no single test denying sandboxes each other's T3"]
    variants = {
        "base": (sec["base"], base_tests),
        "mesh": (sec["base"] + sec["mesh"], [t for t in base_tests if t not in replaced] + mesh_tests),
    }
    for name, (objs, ts) in variants.items():
        for form in ("grants", "acls"):
            rs = rules(objs, form)
            label = f"{name} policy ({form})"
            if not rs:
                failed.append(f"{label}: no rules")
            failed += run_tests(rs, ts, label)
            for port in (22, 8443):
                if reaches(rs, TAG, TAG, port):
                    failed.append(f"{label}: a sandbox reaches another sandbox on {port}")
            for port in (443, 8443):
                if not reaches(rs, ME, TAG, port):
                    failed.append(f"{label}: you don't reach the sandbox on {port}")
            if reaches(rs, TAG, TAG, 443) != (name == "mesh"):
                verb = "don't" if name == "mesh" else "do"
                failed.append(f"{label}: sandboxes {verb} reach each other's T3")
    for f in failed:
        print("FAIL", f, file=sys.stderr)
    sys.exit(1 if failed else 0)


main()
