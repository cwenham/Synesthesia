# To do

Ideas to come back to, newest first. None has been agreed or started. What Synesthesia still wants from Meep2 is in [meep2-prompts.md](Design/meep2-prompts.md).

## Scripts and templates in the text

From 24 December 2026, after scripts were coloured as Lua.

- **Colour Liquid templates too.** Their `{{ … }}` and `{% … %}`, on a line or under `template = liquid:`.
  - **Why:** they're the other language Meeplang holds, and the only one left plain.
  - **Needs:** a small lexer. `meep lsp` marks where they are as it does for Lua.
- **Open a script's or template's own file.** ⌘-clicking `#include "units.lua"` or `Render "morning.md.liquid"` could show it beside the canvas, as a verb's C# is.
  - **Why:** half of a pipeline's logic can be in those files, and now they're a trip to another editor.
  - **Needs:** the file read from the pipeline's host, so only local ones at first.

## Pipelines' own MCP servers

From 24 December 2026, after the Listeners tab.

- **Give Claude in the sidebar the pipelines' own tools,** through `meep-mcp pipelines`.
  - **Why:** Claude could then turn a light on, not only explain the pipeline that does it.
  - **Needs:** `meep-mcp` on the host, started through the same tunnel for a remote one, and a confirmation in the app before each call, since these tools act on the world.
- **Set an MCP client up from the Listeners tab.** A button could add `meep-mcp pipelines` to Claude Code, as the app's menu copies the command for Synesthesia's own server.
  - **Needs:** a check that `meep-mcp` is installed, and for a remote host, a command that runs it over SSH, which hasn't been tried.

## Saved state and state machines

From 24 December 2026, after the State and Machines tabs.

- **Show a machine's state on the tiles that use it.** A `Change` or `Check` tile could say `hall: on:bright` under its name.
  - **Why:** where a machine is explains why a `Check` lets nothing through, and now it's a tab away.
  - **Needs:** machines read while such a tile is close enough to read, and something to say when a tile moves many machines, such as the last one moved. A subscription from Meep2 would be better than asking every few seconds.
- **Draw a machine as a diagram.** Its states and the moves between them, with the current one lit.
  - **Why:** a `machine` block is a graph already, and it's hard to picture from its text.
  - **Needs:** the model's states and moves from Meep2, which gives only its name and hash.
- **Forget state, or move a machine by hand.** From the State tab's context menu.
  - **Why:** clearing a stuck `Batch` or a stale `Expect` key is what someone looking at saved state often wants next.
  - **Needs:** `meep.state.write`, a box of its own for it in the Auto tabs, and a confirmation in the app that says what will be lost.

## Groups of daemons

From 24 December 2026, after groups were first drawn on the canvas.

- **Say when a group's members run different versions of Meep.** On the group's cards, and beside the crown in the hosts list.
  - **Why:** after an update it's easy to miss one, and a pipeline that moves to it could behave differently.
  - **Needs:** only the versions already read, though members that aren't followed don't give theirs.

- **Hand leadership over from the canvas.** A leader's context menu, or a drag of its crown to another voter, would do what `meep raft lead` does.
  - **Why:** moving leadership before restarting a machine is a routine job, and the canvas already shows which copies are ready to take over.
  - **Needs:** `meep.daemon.control` on the host, a confirmation in the app that says which pipelines will move and whether the new leader has all their state, and a `HostLink` call that `SimulatedHost` and `SimulatedGroup` answer too.
- **Offer to add members that aren't followed.** The cards already name them ("yew, not followed here"); a button could open Add Host with the member's address filled in.
  - **Why:** a group is only drawn in full when all its members are followed.
  - **Needs:** a guess at how to reach the member, since `GET /raft` gives its `meep://` address, not how Synesthesia would connect. Over TLS that's the same host and port; through SSH only the host is known.
- **A simulated group in the View menu,** beside Show Simulated Host.
  - **Why:** to see standby, merging and a lost member without setting three daemons up.
  - **Needs:** `SimulatedGroup` started from the app with three hosts, and a way to cut one off and to move leadership, so the changes can be watched.
