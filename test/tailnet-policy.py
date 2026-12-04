"""Check host/tailnet-policy.md's snippets against its own policy tests.

Tailscale runs the "tests" and "sshTests" when the user saves the policy;
this runs them here first, on a small model of Tailscale's rules, so the
snippets the user pastes can't contradict each other. The model knows three
kinds of device: YOUR_LOGIN's, one of another member invited to the tailnet,
and one tagged tag:t3-sandbox. It checks the base and mesh policies in
both grants and acls form. Only your devices reach T3, the desktop or SSH.
A sandbox only reaches other sandboxes' T3 when the mesh is allowed.
Usage: tailnet-policy.py POLICY_MD
"""

import json
import re
import sys

ME, OTHER, TAG = "YOUR_LOGIN", "other@example.com", "tag:t3-sandbox"
# Which selectors each kind of device matches. "autogroup:member" includes
# invited members (Tailscale's policy syntax reference).
MATCHES = {
    ME: {ME, "autogroup:member", "*"},
    OTHER: {OTHER, "autogroup:member", "*"},
    TAG: {TAG, "*"},
}


def kind(o):
    if "tagOwners" in o:
        return "tagOwners"
    if "ip" in o:
        return "grant"
    if "users" in o:
        return "ssh"
    if "action" in o:
        return "acl"
    if "proto" in o:
        return "test"
    return "sshTest"


def snippets(text):
    """Each section's JSON object lines, parsed: base first, then by heading."""
    sections, name = {"base": []}, "base"
    for line in text.splitlines():
        if line.startswith("## "):
            name = "mesh" if line.startswith("## Optional mesh") else line
            sections[name] = []
        elif re.match(r'\s+\{"(src|action)"', line):
            sections[name].append(json.loads(line.strip().rstrip(",")))
        elif line.lstrip().startswith('"tagOwners":'):
            sections[name].append(json.loads("{" + line.strip().rstrip(",") + "}"))
    return sections


def with_mesh(objs, mesh, failed):
    """OBJS with the mesh section applied: its test replaces the base test
    that denies sandboxes each other's T3, as its text says."""
    replaced = [o for o in objs if kind(o) == "test" and o.get("deny") == [f"{TAG}:443"]]
    if len(replaced) != 1:
        failed.append("the base policy has no single test denying sandboxes each other's T3")
    return [o for o in objs if o not in replaced] + mesh


def port(p):
    """A rule's port, from "tcp:443", "443" or "*"; None for any port."""
    p = p.rsplit(":", 1)[-1]
    return None if p == "*" else int(p)


def rules(objs, form):
    """(source selectors, destination selector, port) for each rule of FORM."""
    out = []
    for o in objs:
        if form == "grants" and kind(o) == "grant":
            out += [(set(o["src"]), d, port(p)) for d in o["dst"] for p in o["ip"]]
        elif form == "acls" and kind(o) == "acl" and o["action"] == "accept":
            out += [(set(o["src"]), d.rsplit(":", 1)[0], port(d)) for d in o["dst"]]
    return out


def reaches(rs, src, dst, port):
    return any(MATCHES[src] & s and dst in MATCHES and d in MATCHES[dst] and p in (None, port) for s, d, p in rs)


def ssh_as(objs, rs, src, user):
    """Whether SRC may SSH into the sandbox as USER: Tailscale SSH needs both
    an ssh rule and network access to port 22."""
    allowed = any(
        kind(o) == "ssh" and o["action"] in ("accept", "check") and MATCHES[src] & set(o["src"])
        and TAG in o["dst"] and user in o["users"]
        for o in objs
    )
    return allowed and reaches(rs, src, TAG, 22)


def run_tests(objs, rs, label):
    failed = []
    for t in (o for o in objs if kind(o) == "test"):
        for want, key in ((True, "accept"), (False, "deny")):
            for target in t.get(key, []):
                dst, port = target.rsplit(":", 1)
                if reaches(rs, t["src"], dst, int(port)) != want:
                    failed.append(f"{label}: {t['src']} -> {target} should be {'allowed' if want else 'denied'}")
    for t in (o for o in objs if kind(o) == "sshTest"):
        for want, key in ((True, "accept"), (False, "deny")):
            for user in t.get(key, []):
                if ssh_as(objs, rs, t["src"], user) != want:
                    failed.append(f"{label}: {t['src']} SSH as {user} should be {'allowed' if want else 'denied'}")
    return failed


def main():
    sec = snippets(open(sys.argv[1]).read())
    failed = []
    # The guide's replacement for the default allow-everything rule is part
    # of the base policy, so the checks below cover it. Narrowing only that
    # rule's source, which the guide warns against, must fail them.
    members = [o for o in sec["base"] if kind(o) in ("grant", "acl") and o["src"] == ["autogroup:member"]
               and all(d.startswith("autogroup:member") for d in o["dst"])]
    if {kind(o) for o in members} != {"grant", "acl"}:
        failed.append("the guide has no grant and acl in place of the allow-everything rule")
    narrowed = sec["base"] + [{"src": ["autogroup:member"], "dst": ["*"], "ip": ["*"]}]
    if not reaches(rules(narrowed, "grants"), OTHER, TAG, 8443):
        failed.append("the model misses the leak of an allow-everything rule with only its source narrowed")
    owners = [o["tagOwners"].get(TAG) for o in sec["base"] if kind(o) == "tagOwners"]
    if owners != [[ME]]:
        failed.append("the sandbox tag must be owned by your login")
    variants = {
        "base": sec["base"],
        "mesh": with_mesh(sec["base"], sec["mesh"], failed),
    }
    for name, objs in variants.items():
        has_mesh = name == "mesh"
        if not any(kind(o) == "sshTest" for o in objs):
            failed.append(f"{name}: no sshTests")
        for form in ("grants", "acls"):
            rs = rules(objs, form)
            label = f"{name} policy ({form})"
            if not rs:
                failed.append(f"{label}: no rules")
            failed += run_tests(objs, rs, label)
            for port in (22, 8443):
                if reaches(rs, TAG, TAG, port):
                    failed.append(f"{label}: a sandbox reaches another sandbox on {port}")
            for port in (22, 443, 8443):
                if reaches(rs, OTHER, TAG, port):
                    failed.append(f"{label}: another member reaches the sandbox on {port}")
                if not reaches(rs, ME, TAG, port):
                    failed.append(f"{label}: you don't reach the sandbox on {port}")
            for src in (OTHER, TAG):
                if ssh_as(objs, rs, src, "agent"):
                    failed.append(f"{label}: {src} can SSH into the sandbox")
                # Also on its own, so a rule that's too broad fails before a
                # port 22 rule that's too broad joins it.
                if any(kind(o) == "ssh" and MATCHES[src] & set(o["src"]) for o in objs):
                    failed.append(f"{label}: an ssh rule lets {src} in")
            if ssh_as(objs, rs, ME, "root"):
                failed.append(f"{label}: you can SSH into the sandbox as root")
            if not ssh_as(objs, rs, ME, "agent"):
                failed.append(f"{label}: you cannot SSH into the sandbox as agent")
            if reaches(rs, TAG, TAG, 443) != has_mesh:
                verb = "don't" if has_mesh else "do"
                failed.append(f"{label}: sandboxes {verb} reach each other's T3")
    for f in failed:
        print("FAIL", f, file=sys.stderr)
    sys.exit(1 if failed else 0)


main()
