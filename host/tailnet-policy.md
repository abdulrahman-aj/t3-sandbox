One-time tailnet policy change, so the sandbox can't reach your devices.

The sandbox joins your tailnet tagged `tag:t3-sandbox`. A tagged device isn't yours, so rules for your own devices
stop covering it. Edit the policy at https://login.tailscale.com/admin/acls/file:

1. Define the tag. Add, or merge into an existing "tagOwners":

       "tagOwners": {"tag:t3-sandbox": ["autogroup:admin"]},

2. Let people reach T3 on the sandbox's HTTPS address. In "grants":

       {"src": ["autogroup:member"], "dst": ["tag:t3-sandbox"], "ip": ["tcp:443"]},

   or, if your policy uses "acls":

       {"action": "accept", "src": ["autogroup:member"], "dst": ["tag:t3-sandbox:443"]},

3. Make Tailscale enforce the isolation. Add, or merge into an existing "tests":

       "tests": [{"src": "tag:t3-sandbox", "proto": "tcp", "deny": ["YOUR_LOGIN:22", "YOUR_LOGIN:443"]}],

   Tailscale rejects any save that would let the sandbox reach your devices. If saving fails on it, a rule with
   "src": ["*"] is the usual cause, like the default policy's: "*" includes tagged devices. Narrow it, for example
   to "autogroup:member", and give any other tags that relied on it their own rules.

Then run `t3-sandbox up` again; it asks you to log the sandbox in once more to apply the tag.
