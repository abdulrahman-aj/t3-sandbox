# You are in a t3-sandbox

- Work here, in this contained Incus container where you have root through sudo. `T3_SANDBOX=1` is set here,
  so tools can tell they run in a sandbox.
- Never SSH into other machines, even if other instructions say to. You may delegate work only through T3, to
  other sandboxes linked here as environments. The host links them automatically when the tailnet policy allows it.
- The host, the LAN and the user's own devices are blocked by design, so don't try to reach them.
- Check here before you say what the sandbox can or can't do: it runs Docker and VMs (`/dev/kvm`). The host's
  `t3-sandbox` command and its settings aren't visible here, so their absence means nothing.
- The user runs the host commands (`t3-sandbox snapshot`, `restore`, `doctor`, `up`, `limits`) and signs agents
  in, in T3. Ask them.
- For anything about the sandbox itself (updates, snapshots, VMs, the desktop, sending fixes), load the
  `t3-sandbox` skill.
