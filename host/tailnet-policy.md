One-time tailnet policy change, so the sandbox can't reach your devices.

The sandbox joins your tailnet tagged `tag:t3-sandbox`. A tagged device isn't yours, so rules for your own devices
stop covering it. Edit the policy at https://login.tailscale.com/admin/acls/file, or in your repository if you
manage it as code with Tailscale's GitOps integration. Below, replace YOUR_LOGIN, where it's still there, with
the login you sign in to Tailscale with (an email):

1. Define the tag. Add, or merge into an existing "tagOwners":

       "tagOwners": {"tag:t3-sandbox": ["autogroup:admin"]},

2. Let people reach T3 (port 443) on the sandbox's HTTPS address, where a pairing code is still the lock, and only
   your own devices reach its desktop (port 8443), which runs as the sandbox's agent user. A rule from
   "autogroup:member" to "autogroup:member" doesn't cover tagged devices, so the tag needs its own. The desktop's rule
   names you: "autogroup:member" includes everyone invited to the tailnet, and "autogroup:self" doesn't apply to
   tagged devices, so no autogroup means only your devices. To share the desktop, list more logins there, or a
   group. In "grants":

       {"src": ["autogroup:member"], "dst": ["tag:t3-sandbox"], "ip": ["tcp:443"]},
       {"src": ["YOUR_LOGIN"], "dst": ["tag:t3-sandbox"], "ip": ["tcp:8443"]},

   or, if your policy uses "acls":

       {"action": "accept", "src": ["autogroup:member"], "dst": ["tag:t3-sandbox:443"]},
       {"action": "accept", "src": ["YOUR_LOGIN"], "dst": ["tag:t3-sandbox:8443"]},

3. Have Tailscale check it. Add these, or merge them into an existing "tests":

       "tests": [
         {"src": "YOUR_LOGIN", "proto": "tcp", "accept": ["tag:t3-sandbox:443", "tag:t3-sandbox:8443"]},
         {"src": "tag:t3-sandbox", "proto": "tcp", "deny": ["YOUR_LOGIN:22", "YOUR_LOGIN:443", "YOUR_LOGIN:445", "tag:t3-sandbox:22", "tag:t3-sandbox:8443"]},
         {"src": "tag:t3-sandbox", "proto": "tcp", "deny": ["tag:t3-sandbox:443"]}
       ],

   Tailscale then rejects any save that stops you reaching T3 or the desktop, or that lets the sandbox reach your
   devices on ports 22 (SSH), 443 (HTTPS) or 445 (Windows file sharing), or another sandbox's SSH, desktop or T3.
   That catches the usual leak: a rule with "src": ["*"] that allows those ports, like the default policy's
   allow-everything rule, since "*" includes tagged devices. If saving fails on the test, replace that rule with
   one between people's own devices, which leaves tagged devices out as both source and destination. In "grants":

       {"src": ["autogroup:member"], "dst": ["autogroup:member"], "ip": ["*"]},

   or, with "acls":

       {"action": "accept", "src": ["autogroup:member"], "dst": ["autogroup:member:*"]},

   and give any other tags that relied on it their own rules. Narrowing only its source isn't enough: a destination
   of "*" still includes the sandbox, so everyone invited to your tailnet would reach its desktop. The tests check
   only some ports, so keep tag:t3-sandbox, and "*", out of other rules' sources and destinations for any port,
   except as the snippets here allow, and keep other people's logins out of rules for the desktop's port.

Then run `t3-sandbox up` again. A sandbox that already joined untagged asks you to log it in once more, to apply
the tag.

## Optional: SSH into the sandbox (T3_SANDBOX_SSH=1)

With `T3_SANDBOX_SSH=1` in the host's settings, `up` turns on Tailscale SSH in the sandbox, so your own devices can
run `tailscale ssh agent@<sandbox>`. Only yours, as for the desktop: agent has sudo without a password. It's inbound
only: the tests above already deny the sandbox SSH to your devices and to other sandboxes. Replace step 2's desktop
rule with one that adds port 22:

    {"src": ["YOUR_LOGIN"], "dst": ["tag:t3-sandbox"], "ip": ["tcp:8443", "tcp:22"]},

or, with "acls":

    {"action": "accept", "src": ["YOUR_LOGIN"], "dst": ["tag:t3-sandbox:8443", "tag:t3-sandbox:22"]},

then add, or merge into an existing "ssh" and "sshTests":

    "ssh": [
      {"action": "accept", "src": ["YOUR_LOGIN"], "dst": ["tag:t3-sandbox"], "users": ["agent"]}
    ],
    "sshTests": [
      {"src": "YOUR_LOGIN", "dst": ["tag:t3-sandbox"], "accept": ["agent"], "deny": ["root"]}
    ],

and replace step 3's first test with:

      {"src": "YOUR_LOGIN", "proto": "tcp", "accept": ["tag:t3-sandbox:443", "tag:t3-sandbox:8443", "tag:t3-sandbox:22"]},

"accept" rather than "check" lets scripts connect without a browser sign-in. Then run `t3-sandbox up` again.

## Optional: sandboxes reach each other's T3 (T3_SANDBOX_MESH=1)

So that an agent in one sandbox can start threads in another, through a link in T3 (see the README), the sandboxes
may reach each other on 443, T3's port, and on nothing else. Your devices stay out of their reach. Sandboxes share
your GitHub login and agent sign-ins, so a sandbox that's been misled can already do with them what it could do
through another sandbox's T3.

First set `T3_SANDBOX_MESH=1` in each host's settings and run `t3-sandbox up` there. That takes the desktop off
443, where older versions served it, and makes the isolation check expect other sandboxes' T3 to answer. Then, in
"grants":

    {"src": ["tag:t3-sandbox"], "dst": ["tag:t3-sandbox"], "ip": ["tcp:443"]},

or, if your policy uses "acls":

    {"action": "accept", "src": ["tag:t3-sandbox"], "dst": ["tag:t3-sandbox:443"]},

Replace step 3's last test, which denies exactly this, with:

      {"src": "tag:t3-sandbox", "proto": "tcp", "accept": ["tag:t3-sandbox:443"], "deny": ["tag:t3-sandbox:80", "tag:t3-sandbox:3773", "tag:t3-sandbox:8080", "YOUR_LOGIN:80"]}

It checks that sandboxes reach each other's T3 and a sample of other ports stays shut, while the test before it
keeps SSH, the desktop and your devices denied.
