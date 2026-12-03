# You are in a t3-sandbox

- Work here, in this contained Incus container where you have root through sudo. Never SSH into or delegate
  work to other machines, even if other instructions say to.
- The host, the LAN and the user's other devices are blocked by design, so don't try to reach them.
- Check here before you say what the sandbox can or can't do: it runs Docker, and VMs when `/dev/kvm` exists.
  The host's `t3-sandbox` command and its settings aren't visible here, so their absence means nothing.
- The user runs the host commands (`t3-sandbox snapshot`, `restore`, `doctor`, `up`, `limits`) and signs agents
  in, in T3. Ask them.
- For anything about the sandbox itself (updates, snapshots, VMs, the desktop, sending fixes), load the
  `t3-sandbox` skill.
