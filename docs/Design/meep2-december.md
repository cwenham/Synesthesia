# Following Meep2 from phase 7 to December

Written 24 December 2026, against Meep2 at 5c3aa9d (`synesthesia-handover.md` there, "Since phase 7"). The first round is what could have looked wrong with a current daemon, the new fields of the graph and the verb catalogue, and the simulated host; it's on the branch `claude/meep2-december`. The second is the drawing convention; it's on `claude/drawing-convention`, which starts from the first. What's left is at the end, in the order I'd do it.

## The first round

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

## The second round: the shared drawing convention

The canvas now follows `docs/drawing-pipelines.md` in Meep2, as the VS Code extension's preview does.

![A pipeline with four Taps on Prices: their lines half way to brown, the one on its errors dashed in the pastel they'd otherwise share, and the types each inlet and outlet carries on its arrow](images/december-tangled.jpg)

- **Taps.** The Taps of one module and their lines share a pastel, a different one for each tapped module.
  - **A tangle turns brown:** past two of a kind, a quarter of the way for each Tap, mixed in OKLCH. Plain Taps and those with `@errors` are counted apart.
  - **Particles on their lines** take the line's colour. A busy line is covered by its streaks, so the brown wouldn't show otherwise.
  - **Their lines** pass over the others with an edge in the background's colour, and go round tiles and labels.
- **Why it's brown** is said at the top left of the canvas, with how to tidy it, and on the cards of the Taps and their lines. Clicking it shows the tapped module. Claude hears the same words, as `designAdvice` in `describe_pipeline`. A proposal that tidies a tangle shows the pastel again before it's accepted.
- **Arrows in and out.** Each inlet has a short arrow coming in and each outlet one going out, labelled with the message types, which the card gives in full.
- **Text from outside** has a funnel where it leaves the module that brings it in. The convention doesn't cover this; it's from the hand-over's suggestion.
- **Copies** have a dashed edge, and lines that carry only errors are dashed.
- **Under a tile** go all its parameters as written, and its inflection when it can only be one (`Fetch.HTTP`).
- **Every long wire** now runs level past the tiles it goes by and bends only in the gaps between columns.
- **Order and alignment.** Children are in the order they're written, each module is level with its first child, and each tree is below the one before it. A Tap starts a tree of its own, no higher than what it taps.
  - **The old way** is still there, in Settings › Canvas › Arrange modules: "To cross fewer wires" centres each module on its children and may reorder them.
  - **A pipeline's first row** is now always full, so there's more room above it for the pipeline's name and figures. Zoomed out, they share one line, so they don't cover it.

**Where it's still different from the convention:** an unnamed module is titled `Fetch #3`, as the daemon labels it, with `Fetch.HTTP` on the line below rather than in the title.

## Tests

- **The full suite** passes, with new tests for most of the above. The inspector's modifiers, the message view's row and putting saved probes back have none of their own. The graphs (`december-graph.json`, `copies-graph.json`) were captured from a daemon built at 5c3aa9d.
- **Against that build:** `LiveDaemonTests` and the live language server tests pass, apart from the test of flows between two daemons, which was skipped for want of a second one.
- **The drawing convention:** `DrawingConventionTests` checks the colours, the arrows, the copies' marks, that no Tap's line runs through a tile or its label, that tiles are in the order they're written, and that a proposal clears the advice. `PipelineSpec.tangled` is a pipeline to see it on.

## Not checked

- **In the app itself:** I looked at pictures of the canvas, the cards and the advice, but didn't open the app, so clicking the advice and changing the arrangement in Settings are untried.
- **The drawing with a real daemon's pipeline:** it's been drawn only from the simulated host. The Taps and types of a captured graph are tested.
- **A real standby pipeline:** it needs a group of daemons, so standby is tested only with the simulated host and a reply written from the hand-over.
- **`meep://` and `Replay` against a real daemon:** tested with graphs made in the tests.

## What's left, in order

1. **Groups of daemons** (`GET /raft`): the leader, voters and witnesses on the hosts, and who runs a standby pipeline.
2. **Saved state and machines** (`/pipelines/{name}/state`, `/machines`), read-only at first. Issued credentials need `meep.state.read`, which the settings' Auto tab doesn't ask for yet.
3. **Versions:** `2.0.N` now differs between builds, so the C# pane can say when another host's build isn't this Mac's.
4. **The pipelines' own MCP servers** (`GET /mcp`) listed with a host's listeners.
5. **Script lines coloured as Lua,** since `meep lsp` gives no tokens inside them.

Two gaps are Meep2's to fill: prompts 11 and 12 in [meep2-prompts.md](meep2-prompts.md).
