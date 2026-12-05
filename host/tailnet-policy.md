Set up tailnet policy once so your devices can pair with the sandbox and the sandbox can't reach your devices.

The sandbox joins your tailnet as `tag:t3-sandbox`. Rules for your own devices stop covering it once it has the tag.
Edit the policy at https://login.tailscale.com/admin/acls/file, or in your repository if you manage it with Tailscale
GitOps. Replace YOUR_LOGIN in the snippets with the email you use to sign in to Tailscale.

If you already set up a policy for t3-sandbox, apply the base policy below. Replace the old rule granting
`autogroup:member` access to `tag:t3-sandbox` on 443, whether it is in `grants` or `acls`. Tailscale adds permissions
across rules, so the old rule keeps invited members' access even after you add the new one. Tailscale doesn't catch
this in the tests below because a test's source can't be an autogroup. On a shared tailnet you can add a deny test
whose source is a real invited member's email. Keep any existing mesh grant and its tests.

1. Define the tag. Add or merge into `tagOwners`.

       "tagOwners": {"tag:t3-sandbox": ["YOUR_LOGIN"], "tag:t3-sandbox-worker": ["YOUR_LOGIN"]},

   Anyone who can assign this tag is trusted with full access to your sandboxes. This includes your login and
   tailnet Owners, Admins and Network admins, who can also edit the policy. Tailscale status shows tagged devices
   as `tagged-devices`, without the identity of the person who tagged them.

   Add `tag:t3-sandbox-worker` to `tagOwners` before any sandbox opts in to heavy jobs from your other machines.
   Tailscale requires the login to own the tag before the sandbox can advertise it. Opt in at the first
   interactive `up` prompt or set `T3_SANDBOX_WORKER=yes`. A worker keeps `tag:t3-sandbox`, so the grants
   below already cover it. If `up` reports a mismatch on an existing device, edit its tags in the Tailscale
   admin console. This needs no reauthentication.

2. Give your own devices access to T3 on 443, the desktop on 8443 and Tailscale SSH on 22. To share a service,
   list more logins in the rules for its port. Each login you add to the T3 rule can redeem a pairing code if
   it gets one. In `grants`, add:

       {"src": ["YOUR_LOGIN"], "dst": ["tag:t3-sandbox"], "ip": ["tcp:443", "tcp:8443", "tcp:22"]},

   Or, if your policy uses `acls`, add:

       {"action": "accept", "src": ["YOUR_LOGIN"], "dst": ["tag:t3-sandbox:443", "tag:t3-sandbox:8443", "tag:t3-sandbox:22"]},

   The link timer uses SSH as `agent` to obtain one-time pairing codes. Add or merge these rules into `ssh` and
   `sshTests`. The `accept` action lets the timer connect without a browser sign-in.

       "ssh": [
         {"action": "accept", "src": ["YOUR_LOGIN"], "dst": ["tag:t3-sandbox"], "users": ["agent"]}
       ],
       "sshTests": [
         {"src": "YOUR_LOGIN", "dst": ["tag:t3-sandbox"], "accept": ["agent"], "deny": ["root"]}
       ],

3. Have Tailscale check the policy. Add or merge into `tests`.

       "tests": [
         {"src": "YOUR_LOGIN", "proto": "tcp", "accept": ["tag:t3-sandbox:443", "tag:t3-sandbox:8443", "tag:t3-sandbox:22"]},
         {"src": "tag:t3-sandbox", "proto": "tcp", "deny": ["YOUR_LOGIN:22", "YOUR_LOGIN:443", "YOUR_LOGIN:445", "tag:t3-sandbox:22", "tag:t3-sandbox:8443"]},
         {"src": "tag:t3-sandbox", "proto": "tcp", "deny": ["tag:t3-sandbox:443"]}
       ],

   If you already have the mesh enabled, keep its test in place of the last test above.

   Tailscale rejects a save that stops you reaching T3, SSH or the desktop, or that lets the sandbox reach your
   devices on ports 22 (SSH), 443 (HTTPS) or 445 (Windows file sharing), or another sandbox's SSH, desktop or T3.
   This catches the default allow-everything rule because `*` includes tagged devices. If saving fails on that
   rule, replace it with one between people's own devices. In `grants`, use:

       {"src": ["autogroup:member"], "dst": ["autogroup:member"], "ip": ["*"]},

   Or in `acls`, use:

       {"action": "accept", "src": ["autogroup:member"], "dst": ["autogroup:member:*"]},

   Give any other tags that relied on the old rule their own rules. A destination of `*` would still include the
   sandbox and let every invited member reach it. Keep `tag:t3-sandbox` and `*` out of other rules' sources and
   destinations except as shown here.

Then run `t3-sandbox up` again. A sandbox that already joined untagged asks you to log it in once more to apply
the tag.

## Optional mesh policy

When the mesh grant allows sandboxes to reach each other's T3 on 443, a machine running the link timer pairs
the sandboxes too. Sandboxes still can't reach your devices or each other's SSH or desktop. Sandboxes share your
GitHub login and agent sign-ins, so a sandbox that's been misled can already use those credentials.

Run `t3-sandbox up` with 0.4.0 or later on every host before saving the mesh grant. That moves the desktop off
443, where older versions served it. Then add to `grants`:

    {"src": ["tag:t3-sandbox"], "dst": ["tag:t3-sandbox"], "ip": ["tcp:443"]},

Or, if your policy uses `acls`, add:

    {"action": "accept", "src": ["tag:t3-sandbox"], "dst": ["tag:t3-sandbox:443"]},

Replace step 3's last test with:

      {"src": "tag:t3-sandbox", "proto": "tcp", "accept": ["tag:t3-sandbox:443"], "deny": ["tag:t3-sandbox:80", "tag:t3-sandbox:3773", "tag:t3-sandbox:8080", "YOUR_LOGIN:80"]}

This checks that sandboxes reach each other's T3 and a sample of other ports stays shut. The preceding test
still denies SSH, the desktop and access to your devices.
