One-time tailnet policy change, so the sandbox can't reach your other devices.

The sandbox joins your tailnet tagged `tag:t3-sandbox`. A tagged device isn't yours, so rules for your own devices
(like the default "your devices may SSH to each other") stop covering it. Edit the policy at
https://login.tailscale.com/admin/acls/file:

1. Let admins apply the tag. Add, or merge into an existing "tagOwners":

       "tagOwners": {"tag:t3-sandbox": ["autogroup:admin"]},

2. Rules with "src": ["*"] also let tagged devices reach everything; the default policy has one. In "acls" and
   "grants", change each "src": ["*"] to "src": ["autogroup:member"]. People keep their access, including to the
   sandbox's HTTPS address that T3 links to.

3. Optional, for `tailscale ssh agent@<sandbox>`: add to "ssh":

       {"action": "accept", "src": ["autogroup:member"], "dst": ["tag:t3-sandbox"], "users": ["agent", "root"]},

Then run `t3-sandbox up` again; it asks you to log the sandbox in once more to apply the tag, and
`t3-sandbox doctor` checks that the sandbox can't reach your devices.
