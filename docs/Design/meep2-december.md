# Following Meep2 from phase 7 to December

Written 24 December 2026, against Meep2 at 5c3aa9d (`synesthesia-handover.md` there, "Since phase 7"). This is the first round: what could have looked wrong with a current daemon, the new fields of the graph and the verb catalogue, and the simulated host. What's left is at the end, in the order I'd do it. Nothing is committed; it's on the branch `claude/meep2-december`.

## What's built

- **Standby.** A pipeline another member of its group runs is loaded here but not started.
  - **Drawn** quiet, with neither the grey nor the dashes of something that has gone. Its state's symbol is a moon, and its card and row say what standby means and whom it follows.
  - **Editing:** its text can be saved and its edits accepted, as a running pipeline's can (`PipelineState.isLoaded`, beside `isLive`).
  - **Its `reason`** isn't shown as a fault, in the app or to Claude.
- **Which module made a message.** The message view picks out the module that made each ancestor by its name. That's no longer safe in two cases, so `PipelineGraph.maker(called:ofMessagesFrom:)` decides, and the row says why when nothing is picked out:
  - **Copies** made by `Distribute` share a name: only those the message could have come through count.
  - **Messages carried whole** from another daemon (`meep://`) or a recording (`Replay`) name the other pipeline's modules.
- **Several modules of one name** elsewhere: Claude's tools refuse the name and list the keys, and a saved probe is only put back by name when one module has it.
- **`@trust`.** A module's card says what its messages are trusted with, and the palette marks verbs that bring in text from outside. The inspector offers `@trust` and `@state`.
- **Roles.** `tap` and `router` have styles of their own, pale lilac and lime, and each role's meaning is on hover.
- **Tiles** show Meep2's short form (`summary`) where there is one: `07:00 Mon–Fri`.
- **Writing a new module's line:**
  - **Keywords** (`by`, `into`, `from`, `where`, `per`) have no `=`, and cards show them so too.
  - **Schedules and time zones** are quoted when they must be; a period such as `5m` isn't.
  - **`Insert`'s and `Update`'s columns** are typed as `column=value` pairs.
- **Listeners** say what they serve (MCP) and the name of the secret that opens them.
- **`RecordedMessage`** is shown as the type it was recorded as.
- **Claude's tools** give all of this: `trustedWith`, `serves`, `openedBySecretNamed`, `copyOf`, and a note on standby.
- **The simulated host** can be given standby pipelines, copies, trust, short forms and listeners' protocols.

**Also fixed:** hover cards with wrapped text were sized for the text before it wrapped, so their first and last lines spilled over the edges. All the cards now use `WrappedToWidth`.

## Tests

- **The full suite** passes, with new tests for most of the above. The inspector's modifiers, the message view's row and putting saved probes back have none of their own. The graphs (`december-graph.json`, `copies-graph.json`) were captured from a daemon built at 5c3aa9d.
- **Against that build:** `LiveDaemonTests` and the live language server tests pass, apart from the test of flows between two daemons, which was skipped for want of a second one.

## Not checked

- **In the app itself:** I looked at pictures of the cards, but didn't open the app.
- **A real standby pipeline:** it needs a group of daemons, so standby is tested only with the simulated host and a reply written from the hand-over.
- **`meep://` and `Replay` against a real daemon:** tested with graphs made in the tests.

## What's left, in order

1. **The shared drawing convention** (`docs/drawing-pipelines.md` in Meep2).
   - **Taps:** a pastel shared by one module's Taps, going brown past two of a kind, with a sentence saying why and how to fix it.
   - **Message types** on the arrows into inlets and out of outlets.
   - **Copies** with a dashed edge.
   - **Text from outside** marked on the canvas, not only on the card.
2. **Groups of daemons** (`GET /raft`): the leader, voters and witnesses on the hosts, and who runs a standby pipeline.
3. **Saved state and machines** (`/pipelines/{name}/state`, `/machines`), read-only at first. Issued credentials need `meep.state.read`, which the settings' Auto tab doesn't ask for yet.
4. **Versions:** `2.0.N` now differs between builds, so the C# pane can say when another host's build isn't this Mac's.
5. **The pipelines' own MCP servers** (`GET /mcp`) listed with a host's listeners.
6. **Script lines coloured as Lua,** since `meep lsp` gives no tokens inside them.

Two gaps are Meep2's to fill: prompts 11 and 12 in [meep2-prompts.md](meep2-prompts.md).
