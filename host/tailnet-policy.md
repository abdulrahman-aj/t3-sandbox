One-time tailnet policy change, so the sandbox can't reach your devices.

The sandbox joins your tailnet tagged `tag:t3-sandbox`. A tagged device isn't yours, so rules for your own devices
stop covering it. Edit the policy at https://login.tailscale.com/admin/acls/file:

1. Define the tag. Add, or merge into an existing "tagOwners":

       "tagOwners": {"tag:t3-sandbox": ["autogroup:admin"]},

2. Let people reach T3 on the sandbox's HTTPS address. In "grants":

       {"src": ["autogroup:member"], "dst": ["tag:t3-sandbox"], "ip": ["tcp:443"]},

   or, if your policy uses "acls":

       {"action": "accept", "src": ["autogroup:member"], "dst": ["tag:t3-sandbox:443"]},

3. Have Tailscale check it. Add, or merge into an existing "tests", with YOUR_LOGIN replaced by the login you
   sign in to Tailscale with (an email):

       "tests": [{"src": "tag:t3-sandbox", "proto": "tcp", "deny": ["YOUR_LOGIN:22", "YOUR_LOGIN:443"]}],

   Tailscale then rejects any save that lets the sandbox reach your devices on SSH or HTTPS, which catches the
   usual leak: a rule with "src": ["*"], like the default policy's, since "*" includes tagged devices. If saving
   fails on the test, narrow that rule, for example to "autogroup:member", and give any other tags that relied
   on it their own rules. Tests take single ports, so a rule that names tag:t3-sandbox as a source still gives
   it whatever that rule allows; don't add one.

Then run `t3-sandbox up` again; it asks you to log the sandbox in once more to apply the tag.
