# To do

Ideas to come back to, newest first. None has been agreed or started. What's left of catching up with Meep2 is a list of its own, in order, at the end of [meep2-december.md](Design/meep2-december.md).

## Groups of daemons

From 24 December 2026, after groups were first drawn on the canvas.

- **Hand leadership over from the canvas.** A leader's context menu, or a drag of its crown to another voter, would do what `meep raft lead` does.
  - **Why:** moving leadership before restarting a machine is a routine job, and the canvas already shows which copies are ready to take over.
  - **Needs:** `meep.daemon.control` on the host, a confirmation in the app that says which pipelines will move and whether the new leader has all their state, and a `HostLink` call that `SimulatedHost` and `SimulatedGroup` answer too.
- **Offer to add members that aren't followed.** The cards already name them ("yew, not followed here"); a button could open Add Host with the member's address filled in.
  - **Why:** a group is only drawn in full when all its members are followed.
  - **Needs:** a guess at how to reach the member, since `GET /raft` gives its `meep://` address, not how Synesthesia would connect. Over TLS that's the same host and port; through SSH only the host is known.
- **A simulated group in the View menu,** beside Show Simulated Host.
  - **Why:** to see standby, merging and a lost member without setting three daemons up.
  - **Needs:** `SimulatedGroup` started from the app with three hosts, and a way to cut one off and to move leadership, so the changes can be watched.
