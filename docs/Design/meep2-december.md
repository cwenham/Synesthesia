# Following Meep2 from phase 7 to December

Written 24 December 2026, against Meep2 at 5c3aa9d (`synesthesia-handover.md` there, "Since phase 7"). The first round is what could have looked wrong with a current daemon, the new fields of the graph and the verb catalogue, and the simulated host; it's on the branch `claude/meep2-december`. The second is the drawing convention; it's on `claude/drawing-convention`, which starts from the first. The third is groups of daemons, on `claude/daemon-groups`, which starts from the second and is written against Meep2 at c4f5fe8. The fourth is saved state and state machines, on `claude/saved-state`, which starts from the third. The fifth is versions, on `claude/meep-builds`, which starts from the fourth. The sixth is listeners and the pipelines' own MCP servers, on `claude/mcp-servers`, which starts from the fifth. Those six are on `main` at 232ebb1. The seventh is scripts coloured as Lua, on `claude/lua-colouring`. The eighth takes up what Meep2 built for Synesthesia's own asks, on `claude/meep-in-step`, against Meep2 at bdef38a (2.0.74).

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

## The third round: groups of daemons

![Ash leads a group of four. Elm follows it and stands by for orders; Oak has been cut off, so its lines are dashed red](images/december-group.jpg)

- **What's read:** each host's `GET /raft`, every 4 s while it's in a group and every 20 s while it isn't, and at once when the set of its standby pipelines changes. It has no subscription. A host that refuses it (404 from an older daemon, 403 without `meep.daemon.observe`) isn't asked again until it reconnects.
- **Put together** in `DaemonGroup` from the hosts followed, since each member knows only part of it: the latest term wins, then a host that answers over one that doesn't, then the leader's own account.
- **On the canvas,** lilac means a group.
  - **Between hosts:** a solid line from the leader to each member.
  - **Between pipelines:** a dashed line from the copy that runs to each that stands by, and a solid one between merged copies.
  - **Dashed red** where two have lost touch.
  - **Zoomed out,** the leader has a ring round it.
  - These lines have no arrowheads or particles, so they don't look like messages. Pointing at one says what it is, and double-clicking shows both ends.
- **In words:** a host's line says "leads its group of 3" or "follows Ash", and a pipeline's "standby for Ash", "merged with Elm" or "not following Ash". The cards give the rest: how far behind a copy is, and why one isn't ready to take over. The hosts list has a crown on the leader, and the mesh's table a Group column.
- **Members that aren't followed** aren't drawn, but the cards name them and say they aren't followed here.
- **Claude's tools:** `groups` in `list_continuum`, `group` in `describe_pipeline` and `groupLinesOnScreen` in `describe_view`.
- **It only reads.** Moving leadership and changing members (`meep.daemon.control`) are left to `meep raft`.
- **The simulated host** can be in a group (`SimulatedGroup`): lead, be cut off, fall behind.

**`meep://` flows.** Meep2 now declares and counts them at both ends (prompt 11, a8d2e06), and the flow map took them nearly as it was. Two things were added: an address without a port means 7380, and an inbox's name must match whole, since `Frames` isn't the start of `FramesToo`. When a Send works its inbox out for each message, the Listen that has heard from it is the one it's drawn to.

## The fourth round: saved state and state machines

![The State tab: what four of a pipeline's modules have saved, and below it two state machines with the state each is in](images/december-state.jpg)

- **A State tab** under a pipeline, between Modules and Probes, has three parts:
  - **What its modules have saved:** how many entries, how big, when it last changed, and whether it merges with the group's. What each is for is on hover, and a module's name selects its tile.
  - **The state machines it uses,** with the state each is in.
  - **What's kept from modules taken out,** and until when, in case they're put back.
- **Contents are read only when asked for.** Selecting a row offers Read Contents, since these are real values and whole messages, and Meep2 sends all of a pipeline's at once. The first 200 entries are shown.
- **A Machines tab** under a host lists every state machine there, or its group's, with who loaded each model.
- **Asked only while a tab shows,** every 10 s. There's no subscription, and each time makes a running pipeline write what has changed, which wears an SD card.
- **Permission.** It needs `meep.state.read`, which a daemon doesn't list among what a client holds, so a refusal (403) is how Synesthesia learns. The tab then gives the daemon's reason and stops asking until it reconnects.
  - **The Auto tabs** have a "saved state" box beside observe, inject and control, off unless ticked. It gives the unscoped permission: every pipeline's state and all the machines.
- **Claude's tools:** `read_saved_state` gives what's kept and where machines are, without contents. `read_saved_contents` gives the entries, and the sidebar asks the person first, as with `sample_tap`.
- **It only reads.** Forgetting state or moving a machine by hand (`meep.state.write`) is left to `meep`.
- **The simulated host** can keep state and machines (`PipelineSpec.lamps`), or refuse to say.

## The fifth round: which build a host runs

The C# beside the canvas is always this Mac's copy. Now that `version` differs between builds, Synesthesia compares the host's with this Mac's and says what that means:

- **Different:** "Lab runs Meep 2.0.52, and this is the C# of this Mac's 2.0.60, so what Lab runs may be different."
- **The same:** it's most likely what the host runs. Not certainly, since builds from two branches can share a number.
- **A daemon on this Mac** that differs from this Mac's `meep` is noted too. It's usually one that hasn't been restarted since an update.
- **A verb this Mac's Meep doesn't know:** if the builds differ, the pane says that may be why.
- **Not comparable:** `1.0.0`, which every build before the numbering gave, against itself, and `2.0.0`, which a build made without git gives, against another `2.0.N`. The old note stays. For a plugin's module Meep's version says nothing, so the note is about the plugin.

This Mac's version is from `meep --version`, run once each time `meep lsp` starts, since `meep lsp` doesn't give one. It will be taken from `serverInfo` if Meep2 adds it (prompt 9).

- **The mesh's table** has a Meep column with each host's version.
- **Claude's tools:** `read_inflection_source` and `describe_view` give both versions and the note. `describe_verbs` says so when the pipeline's host runs another build.

## The sixth round: listeners, and the pipelines' own MCP servers

![The Listeners tab: two pipelines' MCP servers, one opened with a secret and one with nothing, then a Listen on any network and a meep:// inbox on one address](images/december-listeners.jpg)

- **A Listeners tab** under a host has every place its pipelines listen, their own MCP servers (`Serve.MCP`) first. Each has its module and pipeline, which select them on the canvas, and what it serves, its address, who can reach it, the name of the secret that opens it, and its rate.
- **An MCP server that names no secret** says "nothing" in orange, since whatever can reach it may use its tools.
- **How to use them** is said above the table: `meep-mcp pipelines`, run on that host, offers all their tools to Claude or another MCP client.
- **`GET /mcp` isn't asked.** It's the daemon's listeners with only the `mcp` ones kept, and the subscription already sends them all as they change.
- **Their tools aren't listed.** Meep2 leaves that to whoever connects (its Q652), and connecting takes the secret's value, which isn't Synesthesia's to read.
- **Rates** come only while the canvas shows a pipeline closely enough to count its modules or its flows.
- **Claude's tools:** `list_continuum` gives each host's `pipelinesMCPServers`, and says they're separate from Synesthesia's own tools.
- **The simulated host** has `PipelineSpec.notes`, with an MCP server and a Listen.

## The seventh round: scripts coloured as Lua

![A library of two scripts, one of them fenced, a script under a Run and one on Run's own line, all coloured as Lua; a Liquid template's lines are left plain](images/december-lua.jpg)

- **Every place Meeplang takes Lua** is coloured: `script Name lua`, `script = lua:`, between ``` lines, and `lua'…'` on a line.
- **Where scripts are** comes from `meep lsp`: it marks `lua` as a keyword wherever it reads a script, and gives the script's lines no tokens (`EmbeddedScript`). While a line below can't be read either, its indent says it isn't the script's.
- **A small lexer** (`LuaLexer`) does the colouring, as for C# in step 10. The colours mean what they do in Meeplang: `msg` is the same pink, and `meep` and Lua's libraries look like a plugin's name.
- **⌘-clicking a function in a script** does nothing. It's coloured like an inflection, but has no C# to open.
- **Liquid** (`template = liquid:`) stays plain, and on one line it's a string, as before.
- **`machine` blocks** have no colours at all, the Lua in them included, since `meep lsp` gives them no tokens. Prompt 13 asks for them.

**Also fixed, for modules with a script under them:**

- **The script's last line** wasn't lit with the rest when its module was selected on the canvas.
- **Moving one by dragging** indented the lines between ``` that sit further left than them, which changed the text in the script's long strings (`BranchMove`).

## The eighth round: in step with 2.0.74

Meep2 built prompts 9, 10, 12 and 13, and Synesthesia now uses them. With an older daemon, each works as it did before.

**What a host really runs.** A module on another host showed this Mac's copy of its C#, with a warning.

- **The host's own C# is shown,** from its own catalogue (`GET /verbs`) and the commit it was built from. So is that of a plugin this Mac hasn't got, if the plugin has SourceLink. It's asked for when the host is another machine, or a daemon here that runs another build than this Mac's `meep`, and kept until the daemon restarts or the pipeline's graph changes.
- **This Mac's copy stands in** when the host's can't be read, such as a commit that isn't on GitHub yet. The note says which is shown, and why.
- **Builds are compared by commit,** so two that share a `2.0.N` are told apart, and "the same" is now certain. The commit is in the mesh table's help and in what Claude's tools say.
- **"handles at N"** in the code pane's header goes to the method that handles each message (`runs at N` for a source). A daemon gives the first line of the method's code, so its name is looked for above that (`CSharpText.memberLine`).
- **Claude's tools:** `describe_verbs`, with a pipeline's address, describes the host's own verbs and says so. `read_inflection_source` gives `handlerLine` and `whatTheHostRuns`.

**Which module made a message.** Tapped messages say it by key, and for one from another daemon, by its pipeline and daemon too.

- **Each ancestor names its maker,** on whichever host: "Tick from Beds, in greenhouse on Lab". Clicking it goes there and picks the module out, when that host is followed.
- **An older daemon** gives only a name, which is worked out as before.
- **Claude's `sample_tap`** gives makers' addresses.

**Setting a host up over TLS (Auto).** Its certificate was trusted as first shown.

- **It's checked first,** against what `meep daemon listener --json` says over SSH. Another certificate is refused, and nothing is kept.
- **The address can be left empty.** The daemon's own are tried, the name used for ssh first, and one that answers with the right certificate, for that name, is used.
- **No client certificate is made** when the daemon says it never asks for one.
- **A `meep` before 2.0.74** isn't asked, since before 2.0.70 the command would start a daemon. Its certificate is trusted as first shown, and the log says so.

**Also:**

- **`machine` blocks** are coloured, the Lua in them included, with no change here.
- **`received` includes what a gate refused,** so the simulated host counts that way too.
- **Fixed:** hosts reached over TLS counted as this Mac when saying whose C# was shown, so there was no warning for them.

## Tests

- **The full suite** passes, with new tests for most of the above. The inspector's modifiers, the message view's row and putting saved probes back have none of their own. The graphs (`december-graph.json`, `copies-graph.json`) were captured from a daemon built at 5c3aa9d.
- **Against that build:** `LiveDaemonTests` and the live language server tests pass, apart from the test of flows between two daemons, which was skipped for want of a second one.
- **The drawing convention:** `DrawingConventionTests` checks the colours, the arrows, the copies' marks, that no Tap's line runs through a tile or its label, that tiles are in the order they're written, and that a proposal clears the advice. `PipelineSpec.tangled` is a pipeline to see it on.

- **Groups:** `GroupTests`, `ContinuumGroupsTests`, the renderer's and the cards' pictures and the tools' tests use the simulated group. `raft-leader.json` and `raft-follower.json` were captured from a real one.
- **A real group:** `LiveGroupTests` followed three daemons on this Mac, with a pipeline on standby and one merged. After `meep raft lead` moved leadership, every host agreed within 2 s of the first saying so. After the leader was killed and the others chose another, within 5 s.
- **A real `meep://` flow** between two daemons built at c4f5fe8 passes `LiveFlowTests` and `LiveFlowEvidenceTests`: one flow, declared and observed, named at both ends.
- **Saved state:** `SavedStateTests`, `StateViewsTests` and the tools' tests use the simulated host. `state.json`, `state-entries.json` and `machines.json` were captured from a daemon built at c4f5fe8, just after a `Batch` was taken out of its pipeline. `LiveStateTests` passed against that daemon: every container was matched with its module, and both machines were found.
- **Versions:** `LiveBuildTests` compared a daemon built from Meep2's `main` at eaa6507 (2.0.64) with this Mac's installed `meep` (2.0.44), which differ, and with its own build, which doesn't.
- **Listeners:** `LiveListenerTests` matched a real daemon's listeners with their modules: a Listen, and an MCP server announced by Meep2's test plugin, which names no secret and serves nothing.
- **The eighth round:** `HostVerbsTests`, `DaemonListenerTests` (a stand-in for ssh, and a TLS server on this Mac), `HostContractTests`, `MessageFamilyTests`, and more in `CodeLevelTests`, `MCPTests` and `CodeToolTests`. `info-build.json`, `tap-from.json`, `host-verbs.json` and the tokens of `machines.meep` were captured from 2.0.74.
- **Against real 2.0.74 daemons:** `LiveOriginTests` followed a message from one daemon back to the other that sent it over `meep://`. `LiveSetupTests` set up a test copy on a Raspberry Pi, finding its address and checking its certificate. The other live tests that need one daemon or `meep lsp` pass too.
- **Scripts:** `ScriptTests` checks the lexer, and the colouring of `scripts.meep` with the tokens a real `meep lsp` (2.0.64) gave for it. `LiveScriptTests` does the same with the server running, and while the text is edited.

## Not checked

- **In the app itself:** I looked at pictures of the canvas, the cards and the advice, but didn't open the app, so clicking the advice and changing the arrangement in Settings are untried.
- **The drawing with a real daemon's pipeline:** it's been drawn only from the simulated host. The Taps and types of a captured graph are tested.
- **Groups on separate machines, or in the app:** the real group was three daemons on one Mac, followed by the tests rather than the app. Witnesses and learners are tested only in the simulated group.
- **Saved state with a credential, or in a group:** the real daemon was reached as its own user, who may read everything. The refusal, and state that merges with a group's, are tested only with the simulated host, and no real credential has been issued with the "saved state" box ticked.
- **The State and Machines tabs in the app:** I looked at pictures of them, but haven't clicked through them. The same goes for the Listeners tab, the mesh table's Meep column, and the script colours and lit lines in the text view.
- **A real `Serve.MCP`:** it takes a secret from a vault, so the plugin's own module, and a secret's name from a real daemon, are untried.
- **The eighth round in the app:** I looked at pictures of an ancestor's line and the empty address field, but didn't open the app. Going to a module on another host by clicking an ancestor, the "handles at" link and the Auto tab itself are untried there.
- **A host's C# read from GitHub at its own commit:** the tests stand in for GitHub. The address and lines a real daemon gave for `Fetch.HTTP` were checked against GitHub by hand, and are right.
- **A message from a real recording:** only one from another daemon was tried.

## What's left

Nothing on the list this began with. What's open between Synesthesia and Meep2 is at the top of [meep2-prompts.md](meep2-prompts.md#where-it-stands-25-december-2026). Ideas for later are in [ToDo.md](../ToDo.md).
