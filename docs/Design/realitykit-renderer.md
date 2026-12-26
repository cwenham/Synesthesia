# A RealityKit renderer for the stage

Written 27 November 2026. A plan for the second renderer that [architecture-round-1.md](architecture-round-1.md) foresaw in section 7: "the city-builder view … would be a second renderer of the same stage, in RealityKit, without touching layout or data." It replaces nothing yet. The Metal canvas stays, and the person switches between the two. Your answers to its questions (R1 to R7, at the end) are folded into the steps as of 4 December 2026, and so are step 0's results ([realitykit-spike.md](realitykit-spike.md)). On 26 December 2026 it was checked against the month's work on `main`, and steps 1 to 3 gained what that added.

## Where things stand

The canvas is 2D, with a 2.5D look:

- **`Camera`** (`Stage`) is a centre and a scale, with no tilt or perspective.
- **The shaders** put everything at z = 0, with no depth buffer. A tile's depth is its face drawn again, a little lower each time, in the fragment shader (`sdBody`).
- **`StageSnapshot`** holds `CGPoint`s and `CGRect`s, with no height and no model.
- **The camera's scale is the only zoom.** Hit-testing, label placement, culling (`screen`), level of detail (`plateness`, `tilesShown`, `shownAs`) and widths in points all use `camera.scale`, `viewPoint` and `worldPoint`. There are about 70 uses, mostly in `ContinuumStage`, `ContinuumFlows` and `PipelineStage`.

The stage is already independent of the renderer, which is what makes this plan possible. The work is mostly in two places: making `Camera` and the snapshot 3D-aware, and building a retained RealityKit scene from a snapshot that's rebuilt every frame.

## What this Mac allows

The design keeps to macOS 15 with no macOS 26 features, and this Mac runs 15.8. I checked the macOS 26.2 SDK's interfaces for what RealityKit offers at macOS 15:

| Needed for | API | macOS 15? | visionOS? |
|---|---|---|---|
| The view | `RealityView` (on the Mac, `RealityRenderer` in an `MTKView`: see step 6) | yes | yes |
| Particles and wires written by the GPU | `LowLevelMesh` with `replace(bufferIndex:using:)` from a command buffer | yes | yes |
| The glyph atlas as a texture | `LowLevelTexture` | yes | yes |
| Distance-field text, glowing particles | `ShaderGraphMaterial` | yes | yes |
| Metal surface shaders | `CustomMaterial` | yes | **no** |
| Pictures without a window (tests, `capture_view`) | `RealityRenderer` | yes | yes |
| Thousands of tiles in one draw | `MeshInstancesComponent` | **no, macOS 26** | 26 |
| Extruded tile shapes | `MeshResource(extruding: Path)` | yes, but it takes SwiftUI's `Path` | yes |
| SwiftUI views attached to entities | `RealityView` attachments | **not on macOS** | yes |

What follows from that:

- **Materials are `CustomMaterial`s (R1),** with Metal surface shaders that share their distance-field code with `MetalStage`'s: the tiles' outlines, the glyphs and the particles' styles are written once for both renderers. This rules out visionOS until it's ported to Shader Graph, which can wait, since visionOS isn't to be built until a newer version comes out (R4). Surface shaders are compiled at run time, as the Metal stage's are, so `build-app.sh` needs no Metal step. RealityKit's header isn't on the system, so a prelude of our own declares the `[[visible]]` functions of RealityKit's surface-shader API that we use. Step 0 proved this works. It depends on RealityKit's internal names staying the same, so a test guards it (step 3). The fallback is building a `.metallib`, which needs Xcode's Metal Toolchain component, not installed on this Mac.
- **Tiles are meshes the renderer builds itself** (`MeshDescriptor`) from each `TileShape`'s outline, rather than `MeshResource(extruding:)`, which would bring SwiftUI into a core target.
- **Without instancing, tiles of one shape are merged into one `LowLevelMesh`.** Step 0 measured about 4 µs of CPU for each entity every frame, even standing still, so 2,000 tile entities used the whole 8.3 ms budget, while the same tiles merged took 0.6 ms.
- **Labels are drawn in the scene from the glyph atlas,** not as attached SwiftUI views.

## The shape of it

```
ContinuumStage ──frame(at:viewSize:)──▶ StageSnapshot ──▶ StageRenderer (Metal, flat)
                                             │
                                             └──────────▶ RealityStage.Reconciler ──▶ entities under one root
                                                          (by id: add, update, remove)
```

- **A new target, `RealityStage`,** depends on `Stage` and on `MetalStage`, for the shader code and glyph atlas they share. It imports RealityKit and Metal, but not SwiftUI, AppKit or UIKit, like `MetalStage`. It owns a root `Entity`, and whatever shows it (a `RealityView` on the Mac or iPad, or a `RealityRenderer` in tests) adds that root to its scene.
- **The snapshot stays the interface.** `ContinuumStage` doesn't know which renderer is drawing.
- **RealityKit keeps its scene; the snapshot is rebuilt every frame.** A reconciler matches the two by id: tiles, regions and wires already have ids, and text gets them. It changes only what differs: transforms when something moves, materials when a colour or flash changes, and nothing at all for a still pipeline. Particles are the exception (see step 4).
- **Ground mapping:** the stage's world x becomes RealityKit's x, the stage's y becomes z, and height is y. The root's scale converts world units to metres (step 3).

## Order of work

Each step ends with something that runs, with tests, as the design's steps do.

### 0. Spike (thrown away afterwards)

A scratch target on its own branch, to answer what the plan can't settle on paper:

- **Particles:** 50,000 particles in a `LowLevelMesh`, written by a compute kernel compiled at run time, at 120 Hz in a `RealityView`.
- **`CustomMaterial` from source (R1):** whether a surface shader compiled at run time, as the Metal stage's are, can include RealityKit's header, or whether `scripts/build-app.sh` has to build a `.metallib` with `xcrun metal`. And whether a surface shader can read the extra channels of a `LowLevelMesh`'s vertices, which steps 3 and 4 use to carry each tile's and particle's look.
- **Text:** a `CustomMaterial` whose surface shader samples the existing glyph atlas, as a `LowLevelTexture`, and thresholds its distance field with `glyph_fragment`'s code.
- **Tiles:** 2,000 tile entities against the same tiles merged into one mesh for each shape. Frame time and memory for each.
- **Offscreen pictures:** a `RealityRenderer` frame into a texture and out as a PNG.
- **Input:** whether a `RealityView` on the Mac can sit under the existing mouse, trackpad and drag handling (an `NSView` laid over it, or a view that wraps it), or whether `ARView` in its non-AR mode is needed on the Mac.
- **Drawing both sides of a flip:** a `RealityRenderer` drawing into a texture at 120 Hz while the `RealityView` draws too (see "Room for other visualisations").

**Result:** a short note on each, and the plan amended to suit.

**Done 4 December 2026,** on an Intel iMac Pro (Vega 56, 60 Hz displays), so 120 Hz was judged by frame cost against 8.3 ms rather than seen:

- **`CustomMaterial` from source:** yes, with our own prelude in place of RealityKit's header. Surface shaders can read a `LowLevelMesh`'s `uv2` to `uv7` as `float4`s.
- **Particles:** 50,000 moved by a kernel in 0.07 ms of GPU time. A whole frame at 1080p took 2.4 ms offscreen. The window held 60 Hz except at full 5K size.
- **Text:** sharp at every zoom and tilt tried, with edges sized by `fwidth`. Flat text at a grazing angle can't be read, which bears out step 5's labels that turn to the camera.
- **Tiles:** merge them. Entities cost too much CPU (above).
- **Offscreen pictures:** yes, through `RealityRenderer`.
- **Input:** an `NSView` laid over the `RealityView` gets every event. `ARView` isn't needed.
- **Both sides of a flip:** no. A `RealityView` and a `RealityRenderer` drawing at once fell to 34 and 25 frames a second, far worse than their costs added together.

What follows from these is folded into the steps below.

### 1. A camera that can tilt

In `Stage`, with nothing RealityKit-specific:

- **`Camera` gains `pitch`, `heading` and `fieldOfView`.** `center` stays the ground point at the middle of the view. `scale` stays "points per world unit", now measured at that centre, so the camera's distance follows from the scale and the view's height.
- **`viewPoint` projects, and `worldPoint` casts a ray onto the ground.** At pitch 0 a perspective view of a flat plane is a plain scale and offset, so every caller gets exactly what it gets now. Tests check that against today's arithmetic, to the last point.
- **New:** `visibleGround(in:)`, the ground the view can see, as a quadrilateral and its bounding rect, with a far limit; `scale(at:)`, the scale at a world point; and `ray(through:)`.
- **`viewRect`, `panned` and `zoomed` work when tilted too.** `viewRect` becomes the bounding box of the rect's projected corners, which is what hover cards, labels, accessibility and Claude's tools need. `panned` keeps the ground under the pointer as it's dragged, and `zoomed` keeps the ground under its anchor where it is. The stages' own copies of that arithmetic go through these.
- **`Easing<Camera>`** eases pitch and heading too, with the heading taking the short way round.
- **`StageRenderer` (Metal) is unchanged.** The flat view keeps the pitch at 0.

**Done 26 December 2026.** `Camera` does all of it, in `Stage`; nothing in the app tilts it yet.

- **Flat, every caller gets the same numbers to the last bit,** by the same arithmetic as before. Tests check it across scales.
- **`worldPoint` above the horizon** gives the furthest ground the camera sees that way (8 times its distance from the middle). `ray(through:in:)` gives a line that never meets the ground there, which is what `hit(along:)` needs.
- **Near the horizon, dragging and zooming hold ground lower down the view,** since a point there covers so much ground that following it would fling the view about.
- **`fitting` works tilted,** so showing a pipeline or a host brings all of it into view. `moved(to:scale:)` keeps the tilt, and pipelines' stages say only where to look and how closely, so the tilt stays the Continuum's.
- **The field of view is 35°,** narrow enough to look like a city from the air. The most it tilts is 80°.
- **For step 2:** `tilesReachable`, `settleIfStill` and the on-screen test in `frame` still use the scale at the middle of the view.

### 2. Height in the stage

- **`StageTile.height` shows the module's queue (R5).** A tile with nothing waiting has the theme's base height. It rises with the messages queued at its inputs, on a logarithmic scale up to a cap in the theme, so one queue of a million doesn't dwarf everything else. A height changes by easing over about a second, as the UX notes ask, not jumping with each count. The tile's hover card gives the queue's figure, so the height can always be read as a number. The Metal renderer keeps its fixed tile depth.
- **`StageWire.lift`,** for flows between hosts drawn as arcs that rise off the ground, so busy ones stand out and crossing ones come apart.
- **The stage culls by `visibleGround` and chooses detail with `scale(at:)`** for each district and host, in place of the one `camera.scale`. Near districts show tiles while far ones show totals, and `shownAs` asks the hosts for just that. This is the largest change to `ContinuumStage`.
- **Lines between the members of a Raft group** (`ContinuumGroups`) are culled and sized as flows are.
- **Hit-testing takes a ray** (`hit(along:)`). It meets tile tops at their height, then regions on the ground. `hit(at:)` stays, as a ray through that point.
- **Label placement** works from projected points, as now. Labels behind the camera or past the far limit are left out.
- **A `city` section in `Theme`:** the base height and the queue's cap, the light, the ground's grid, how far the view fades into the background, and the curve of pitch against zoom that step 6 follows.
- **Tests:** hits on tilted views, culling at the edges of the view, and detail chosen per district. They need no renderer.

**Done 26 December 2026,** in `Stage`; nothing in the app tilts yet, so nothing looks different.

- **Heights and the look** are in `Theme.city` (`CityLook`): 10 world units with nothing waiting, up to 130 at 100,000 messages, changing over a second. These are first guesses, to be tuned by eye once step 3 draws them. A ghost lies flat.
- **Flows between hosts rise** by 8 to 24% of their length, higher the busier they are. Their particles say how high they are (`StageParticle.height`), and a stream's follow its path's `lift`. A flow is pointed at where its arc is seen, not on the ground beneath it.
- **`Sight` answers for each place** whether it's seen and how large it is there. Everything drawn at a size on screen asks it: headers, nodes, endpoints, arrowheads, particles, labels. What stands just below the view and reaches up into it isn't culled.
- **Hosts still turn into nodes all together,** by the scale at the middle of the view, so the mesh is drawn one way at a time. Tiles, blocks and what the hosts are asked for are chosen district by district.
- **A line of sight meets a tile's side as well as its top,** and the nearest tile wins, even one standing in front of another pipeline's district.
- **On a map (`Camera.isFlat`) lines of sight come straight down,** so heights change nothing the pointer finds in the Flat view. The City view would draw heights in perspective even when flat, so for step 6 its pitch should stop just short of 0, at 0.1° say, or the pointer would miss tall tiles near the view's edges.
- **For step 5:** labels are placed as if they face the camera (`Sight.area(ofLabel:of:)`), but a tile's own label is still pointed at where it lies on the ground.
- **Flat frames were compared with the old code's** in 27 views, from the boundary in to a module: the same regions, tiles, wires, texts and requests to the hosts. The pointer differs only at the corners beside a Send's or a Listen's point: `TileShape`'s edges were half as steep as the drawn triangle's, which is now put right.

### 3. `RealityStage`: tiles, plates and wires

- **The reconciler** diffs tiles into buffers rather than entities. It knows a tile by its pipeline and its key: `StageTile.id` is only the module's key, which every pipeline's `m1` shares, so the snapshot has to say which pipeline each tile is in. It rebuilds a shape's mesh only when tiles come or go, and otherwise rewrites the channels that changed. A test runs a pipeline through a `SimulatedHost` and counts mesh rebuilds and buffer rewrites. A still pipeline changes nothing after its first frame.
- **Tiles:** one merged `LowLevelMesh` for each `TileShape`, split by district if one gets too large, with no entity per tile. Each prism is the shape's outline, rounded as the shader rounds it now.
  - **Height:** a buffer holds each tile's height, and a kernel writes the tops into the mesh when heights change (0.32 ms of GPU for 2,000 in step 0), so a queue growing (step 2) never rebuilds the mesh.
  - **Look:** the face is in the role's colour with a lit outline, drawn by one `CustomMaterial` using `MetalStage`'s `sdShape`; the sides are darker, after the Mahjong look; the hatched shadow becomes a real one.
  - **Each tile's own look** (role colour, hover, selection, ghosting, the failure flash) goes in the vertices' `uv2` to `uv7` channels, copied there from a per-tile buffer, since a merged mesh has one material.
  - **Hit-testing** stays the stage's own (`hit(along:)`), so nothing needs an entity to point at.
- **Every `LowLevelMesh` is written through a command buffer:** `replace(bufferIndex:using:)` and `replaceIndices(using:)`, filled by a blit or a kernel. Writing from the CPU (`replaceUnsafeMutableBytes`, `withUnsafeMutableBytes`, `replaceUnsafeMutableIndices`) did nothing on this Mac, whose GPU has its own memory. Data the CPU writes for a kernel gets a buffer for each frame in flight.
- **Materials:** unlit ones write `emissive_color`, which is what shows; base colour drew black. Making a material takes 120 to 850 ms, and its first frame up to 600 ms more, so `RealityStage` makes all of them once, when the City view is first chosen, before its first frame.
- **A test guards the prelude:** it draws a material reading `uv2` and `uv3` through `RealityRenderer` and checks the exact pixel colours, so a change to RealityKit's internal names fails loudly.
- **Regions:** flat plates on the ground, with their outline and glow.
- **Wires:** flat ribbons a little above the ground, in one `LowLevelMesh` for each kind, rewritten only when the layout changes. Dashes for declared flows, wires that go back and wires that carry only errors come from the material.
- **What the shared drawing convention draws** (Meep2's `docs/drawing-pipelines.md`), City draws too: the arrows and funnels at a pipeline's edge (`StageSnapshot.arrows`), the casing that keeps crossing wires apart (`StageWire.casing`), and the dashed outline of a copy (`StageTile.isCopy`). Wires are unlit, so the light never turns a Tap's pastel toward brown, which means a tangle and nothing else. A test checks a Tap line's colour by pixel against the Metal stage's.
- **Light and camera:** one directional light with shadows, one ambient light, and a `PerspectiveCamera` driven from `Camera`. The camera's far plane stays at infinity, RealityKit's default. Its near plane is set each frame from its distance to the ground, since the default of 1 cm is too far when zoomed onto a tile. Tone mapping is off, in `RealityRenderer` and in the view, so the theme's colours match the Metal stage's exactly. Step 0 checked `RealityRenderer`'s by pixel; the view's is still to be checked.
- **The origin follows the focus:** the reconciler moves the root entity so the camera's centre on the ground sits at RealityKit's origin. Transforms are 32-bit floats, so this keeps what's in view precise, however far across a large mesh it is.
- **Size in metres is the root's scale,** not a constant in the meshes. Meshes are built in world units, and the root's scale converts them. On the Mac and iPad that scale makes no visible difference, since the camera's distance follows the zoom. On visionOS, when it's built, it sets the Continuum to about a metre across (R4).
- **Pictures:** `SYNESTHESIA_SNAPSHOTS` also saves `RealityRenderer`'s frames, so `RealityStageTests` can be looked at as `MetalStageTests` are. Tests draw a couple of frames before saving, since a new material's first frame is slow. They wait for `onComplete` asynchronously, since it comes on the main thread and blocking that deadlocks.

**Done 26 December 2026,** in `RealityStage`, with `RealityStageTests`. Nothing in the app shows it yet: that's step 6. What came out differently, and what later steps should know:

- **No identities needed.** Each mesh (`RecordMesh`) is made from a list of small records by a kernel that writes all their vertices, so the reconciler only compares lists. If they're the same it does nothing; if not, the GPU writes that mesh again (0.32 ms for 2,000 tiles in step 0). A mesh has room to spare, so tiles coming and going rarely make another. So `StageTile` still doesn't say which pipeline it's in. Steps 4 and 5 can use `RecordMesh` for particles and glyphs.
- **Tiles have a mesh for each shape, size and ghostliness,** made again when the theme changes. Ghosts lie flat, in a see-through material of their own.
- **All wires share one mesh,** in the order the stage gives them, since a casing has to cover the wires before it. The kernel gives each its dashes. Wires and plates are written again when the view zooms, since their widths are in pixels; panning, tilting and turning write nothing.
- **The camera is always 2 m from the middle of the view,** and the root's scale follows the zoom instead. So the near plane, the shadows' reach and their bias hold at every zoom, and nothing has to set the near plane each frame. On visionOS the scale would be fixed.
- **What lies on the ground** is layered by the order it's drawn in (`ModelSortGroup`, and materials that don't write depth), a fraction of a point apart in height.
- **The ambient light is in the materials,** as a share of their colour that they give off themselves. RealityKit has no ambient light at macOS 15, and one from surroundings would differ between `RealityView` and `RealityRenderer`.
- **Lit surfaces are fully rough.** Anything smoother shows the sun as a white glint, even with no specular. Fully rough, RealityKit lights a surface up to about 15% less from some angles, and pale colours a little more than dark ones, so the light's level is set for dark ones (`CityLook.Light.fullIntensity`, measured). Level ground in the sun then has the theme's colour to within 3 in 255 with a white sun; the theme's is slightly warm.
- **A see-through lit material still adds the sun's glare where it's fully clear,** which showed as faint squares round plates, so the surface discards those pixels.
- **An unlit surface's colours are exact:** a Tap's line matches the Metal stage's to within 1 in 255.
- **The view's tone mapping** was checked in step 6, and is why the City isn't drawn in a `RealityView`.

### 4. Particles

- **Streams are drawn by the GPU, as now.** A compute kernel turns each stream (path, spacing, phase, colour, style) into quads in a `LowLevelMesh` every frame, facing the camera, so a million messages a second still cost the same as one. The kernel is compiled at run time, as the Metal stage's shaders are.
- **Facing the camera:** the camera's right and up vectors go to the kernel each frame. Streaks take their direction on screen from the wire's, not the camera's right. Quads are wound anticlockwise as the camera sees them, or they're culled.
- **Lone particles and tracers** go in the same mesh.
- **Particles under and over tiles:** depth now decides that. The `over` lists only need a slight lift.
- **The four styles** (message, rate, fading, tracer) are one unlit `CustomMaterial`, with each particle's style carried in its vertices and drawn by `particle_fragment`'s code.

**Done 26 December 2026,** in `RealityStage`, with two things you asked for after seeing step 3: storeys on the tiles' sides, and a lighter ground. What came out differently, and what later steps should know:

- **Lone particles and streams have a mesh each,** both `RecordMesh`es. A `RecordList` says how many times a mesh repeats its pattern: once for each lone particle, and for streams once for each particle on their paths. The CPU sends a record for each stream and its path's points, as the Metal stage does. Each has room for 1,024 from the start, so a changing number rarely makes another mesh.
- **Written once for both renderers,** in `MetalStage`'s `particleShaderSource`: where each of a stream's particles is, how large its quad is and how each style is drawn. The Flat view's pictures are the same as before to the bit, at three zooms.
- **Only particles are written every frame.** They're also written again when the camera tilts, turns or pans, since they face it; tiles, plates and wires aren't.
- **The ground doesn't write depth,** or it would hide the lower half of every particle on it. Nothing is under it. If step 8 gives it another material, keep that.
- **A streak going toward the view or away is shorter,** down to a dot, so it seems to lie along its wire.
- **Halos and streaks are as bright as the Flat view's:** RealityKit mixes colours in linear light, where what's half clear comes out brighter, so the surface corrects their opacity for the ground's colour.
- **What happens at a tile happens at its height.** `StageWire` has a `startHeight` and an `endHeight`, so what a filter holds back is on its roof, what's dropped falls from the roof to the ground in front, and what expires rises from it like smoke. The messages waiting still heap on the wire coming in, on the ground.
- **Storeys:** a line round a tile for each ten times as many messages (`CityLook.storey`, 24 units), above a ground floor that every tile has. So a tile's storeys give its queue's size: one is about 10, two about 100, three about 1,000. They fade out when they'd be too close together to tell apart.
- **The ground's colour** is `CityLook.ground.color`, `#2E333E` to the Flat view's `#111216`. Plates, casings and dull wires (which had all but vanished) are lighter with it, by less the brighter they are to begin with, so bright colours stay as they were. Taps' colours never change. Tiles stay dark, so they stand out.
- **For step 5:** the labels' dimmer grey (`Colors.detail`) has a contrast of 3.4 to 1 on a plate now, so it needs to be lighter in the City view. On a ground of `#4A5160`, which was tried too, it would be 2.2.

### 5. Text

- **The glyph atlas is shared** with `MetalStage`, as a `LowLevelTexture`, with glyph quads in a `LowLevelMesh`, drawn by the distance-field `CustomMaterial` from step 0. Its edges take their size in pixels from `fwidth`, so they stay sharp when tilted, and the glyph data drops `pixelsPerTexel`.
- **Each glyph comes from its `CTRun`'s own font,** since Core Text substitutes fallback fonts for characters such as ▸ and →, and their glyph numbers belong to the fallback.
- **Labels lie flat on the ground when the view is close to flat, and turn to face the camera as it tilts,** so they stay readable. The hover cards are SwiftUI and stay as they are.

**Done 26 December 2026,** in `RealityStage`, with something you asked for after seeing step 4: a new storey's line glows. What came out differently, and what later steps should know:

- **The glyphs are laid out once for both renderers,** by `GlyphAtlas.glyphs(of:)` in `MetalStage`. `AtlasCopy` copies the atlas to the `LowLevelTexture` on the GPU, and only when a glyph has been drawn for the first time. `pixelsPerTexel` stays in the glyph data for the Flat view, whose pictures of text are the same as before to the bit, at three zooms.
- **Everything the stage says about a label has an anchor,** the point on the ground it's a label of (`StageText.anchor`, `StageRegion.anchor`). The kernel turns it about that point to face the camera, by exactly as much as the view tilts, so on a map it lies flat with no switch between the two. `Sight.area(ofLabel:of:)` says where it's seen, which is where the pointer now finds a tile's label.
- **Labels keep their side of what they label when the view turns.** A tile's is below it in the view, a pipeline's and a host's at the far left corner (`ViewedRect`), and those outside the boundary away from the middle. Step 6's turning needs nothing more.
- **A pipeline's header stands on its plate,** further in the more the view tilts, so the plate's far and left edges don't run through it, but never among its tiles.
- **Meters and the plates behind headers** turn with their text, in a mesh of their own over the wires. Endpoints' markers are in it too, lying on the ground.
- **Colours:** a label is lightened until its contrast with a plate is at least 4.5 to 1 (`CityLook.labelContrast`), which changes the dimmer grey and leaves titles alone.
- **A tile hides the labels behind it,** as it hides wires and messages, so a tall one can cover the label of the tile behind. Hovering over a tile still says all of it.
- **A storey's glow:** when a tile rises past a line, that line shines and lights the wall either side of it, fading over 1.6 seconds (`CityLook.storeyGlowSeconds`). Nothing glows for the height a tile is first seen at, or for a queue wavering about a line.

### 6. The surface and switching between views

- **A second canvas surface:** the Mac target supplies one through `CanvasSurfaceProvider`: an `NSView` holding an `NSHostingView` of a `RealityView` (with `content.camera = .virtual` and a `PerspectiveCamera`) showing the `RealityStage` root, and a transparent `NSView` above it that takes every pointer event, as step 0 showed it does. No `ARView`. The pointer handling in `CanvasMTKView` moves into a class both surfaces share, so tiles still move with a plain drag, now along the ground, and drops land on wires and tiles as before.
- **View ▸ Flat and View ▸ City:** switching between them eases the pitch over about a second, as the UX notes ask, and the camera keeps its centre and scale, so you stay where you were. It's kept per window.
- **Tilting with the zoom, as maps do, is City's default (R6):** flat at the mesh and the boundary, rising as you zoom into a host and further into a pipeline, along the theme's curve. Because the pitch follows the camera's scale, it eases whenever the zoom does.
- **Turning and tilting by hand:** the trackpad's rotate gesture turns the heading. A tilt can also be chosen from the View menu (Flat, Tilted, Low) and a small control on the canvas, so nothing important depends on a modifier key. Choosing one holds that pitch, and View ▸ Tilt with Zoom (ticked by default) goes back to following the zoom. ⌃-click stays the right-click.

**Done 26 December 2026,** in `SynesthesiaMac/CanvasView.swift` and `CanvasFaces.swift`, `Stage/Attitude.swift` and `VisualizationHost.swift`, and `SynesthesiaUI/ViewControls.swift`. What came out differently, and what later steps should know:

- **The City is drawn by `RealityRenderer`, not `RealityView`.** On macOS 15 a `RealityView` maps its colours for a brighter display with no way to stop it: white came out as 214 of 255, and the ground a third darker than the theme's. It also kept updating 60 times a second when hidden. `RealityRenderer` drawing into an `MTKView` gives the theme's colours exactly, costs about the same, and stops when it's paused. `CityRenderer` in `RealityStage` does this, for windows and for pictures.
- **The scene mustn't change while RealityKit is encoding it,** which it does on a thread of its own after `updateAndRender` returns: doing so crashed. `CityRenderer.isReady` says when the last frame has been encoded, and a window leaves out a frame rather than wait.
- **One view takes every event** (`CanvasView`), over two that only draw: a face for each style (`CanvasFaces`). Only the one in front draws. The City's is made the first time it's asked for, and fades in once it has something to show, so the Flat view stays up until then.
- **Its materials are compiled away from the main thread, one after another.** Compiled all at once, 2 tries in 14 failed and one crashed; one after another, 48 of 48 worked, in about 0.4 seconds each once the first was done.
- **`VisualizationHost` holds the style and the tilt,** and each visualisation which way it's turned (`ViewAttitude`). Tilt through `take` and `turn(by:at:)`, never by setting the camera's pitch. Going back to Flat, the City's drawn until it's level.
- **A pipeline shown whole is fitted again as it tilts;** after a pan or a zoom, tilting keeps the centre and the scale.
- **From above, the City is still tilted by a tenth of a degree** (`ViewTilt.fromAbove`), so that the pointer allows for heights. Only the Flat view has none at all (`Camera.isFlat`).
- **Labels give up lines when tilted.** Rows are seen closer together than labels are tall, so a line that would run into the tile in front, or its name, is left out: first what a module is, then what it's doing now, never its name (`TiltedLabels`). The hover card has them all.
- **The controls:** View ▸ Flat (⌘1) and City (⌘2), Tilt, Turn Left and Right (⌥⌘← and ⌥⌘→) and Face Up the Page (⌥⌘↑). On the canvas, by the zoom buttons: Flat or City, and in the City its tilt and a compass, which turns the view when dragged round and faces it up the page when clicked.
- **The style and tilt are kept between runs** for the app, which has one window.
- **`capture_view` draws whichever view is shown** already, brought forward from step 7, since the Metal renderer can't draw a tilted camera.
- **For step 8:** on the iMac Pro, busy with other things, the City drew 40 to 50 frames a second in a window of 1300 × 860 points, and 26 to 39 in one of 1600 × 1000 where the Flat view drew 56. A debug build draws about 8, so judge it in a release one. In both views the main thread also stalls for 0.3 to 0.7 seconds now and then while a pipeline's module table is open, but not on the mesh: a sample put most of it in SwiftUI's updates, so look there too. Measure it with the Mac quiet before changing anything.

### 7. Claude and MCP

- **`describe_view`** says which view is shown, with its pitch and heading and whether the tilt follows the zoom.
- **`show`** can take an `angle`.
- **`capture_view`** draws from `RealityRenderer` when the City view is shown. Done in step 6.
- **Rules:** the tools stay written once, in `Assistant`. Their definitions change between conversations, never during one.

**Done 26 December 2026,** in `Assistant/ViewTools.swift`. What came out differently, and what later steps should know:

- **`show` takes `view`, `tilt` and `heading`** rather than one `angle`. The tilts are the menu's, by the same names (`ViewTilt.choices`), so what Claude picks is ticked in the menu. The heading is in degrees clockwise. A tilt or a heading brings up the City view, and asking for one with the Flat view is refused.
- **It needs no address,** so Claude can change how the canvas is seen without moving it.
- **It waits for the City view to be drawn,** up to 10 seconds the first time, so that a `capture_view` straight after shows it. If it can't be drawn, Claude is told why.
- **`describe_view` has a `view` section:** the visualisation, Flat or City, and for the City its tilt, how many degrees that is from above, its heading and what a tile's height means. While the City is still being made, it says the canvas is flat.
- **The sidebar's note** with each question says when the City view shows, and how it's tilted and turned, so "the tall one behind it" makes sense.
- **`show` offers visualisations once there's more than one,** by `Visualization.name`, so there's nothing to add there when the next one comes. Register them before the tools are made, since the tools' definitions are fixed from then on.
- **The style and tilt Claude chooses are kept between runs,** as the person's own are, and its description tells it to change them only when asked or when it helps.
- **Turning waits for the City** (`VisualizationHost.face`). Before, turning in the second it takes to appear would have turned the Flat view's map.

### 8. Measure, then the background

- **Measure** at 10,000 tiles and 50,000 particles across a mesh of simulated hosts, on a 120 Hz Mac (Apple silicon with ProMotion), profiling with Instruments' Metal System Trace, since RealityKit's own GPU time can't be read from code. Where it falls short, split tiles' meshes further by district, or thin out far districts sooner. Watch for the stall step 0 saw about one frame in 20.
- **On Intel Macs, aim for 60 Hz.** On the iMac Pro, the City view in a full 5K window mostly held 60 Hz, but not always.
- **The starfield** becomes a dome of particles, and the dot grid becomes the ground's material.

**Done 26 December 2026,** measured on the iMac Pro only. The 120 Hz goal is still to be tested, on a Mac that can show it.

**How to measure:** `swift run -c release measure [demo|mesh|worst|table]`, in `Tests/Measure`. It draws both views off screen as fast as they go, at 1300 × 860 points. Milliseconds are the main thread's CPU for each frame, the median. The Mac was hot throughout, and macOS held the processor to between 28% and 57% of its speed for the "after" runs (the `speed` column), so a cool Mac does better than this:

| Scene | View | Before: stage + drawing | After: stage + drawing | Frames a second |
|---|---|---|---|---|
| One pipeline | Flat | 2.7 + 2.1 ms | 1.9 + 0.7 ms | 158 → 136 |
| One pipeline | City, from above | 3.8 + 6.7 | 2.8 + 3.5 | 44 → 37 |
| A host's 4 pipelines | City, low | 5.2 + 7.3 | 3.3 + 3.2 | 41 → 54 |
| One pipeline of 10 hosts' 400 (10,400 modules) | Flat | 1,712 + 134 | 49 + 1.9 | under 1 → 14 |
| One host of the 10 | Flat | 1,880 + 4.2 | 49 + 1.8 | under 1 → 16 |
| All 10 hosts | Flat | 2,204 + 20 | 185 + 20 | under 1 → 4 |
| All 10 hosts | City, low | 2,388 + 54 | 243 + 20 | under 1 → 3 |
| 10,000 tiles and 50,000 particles at once | Flat | 2.4 + 8.7 | 7.1 + 7.2 | 54 → 47 |
| 10,000 tiles and 50,000 particles at once | City, low | 2.3 + 25 | 2.4 + 17 | 21 → 21 |

**What was slow, and what was done:**

- **Working out flows** compared every module with every Listen. `FlowMapBuilder` looks them up instead, on another thread once there are more than 500 modules (`FlowFollower`), and their lines are skipped before their points are worked out if they're out of sight (`FlowPath`).
- **Every frame looked again at every pipeline's modules.** `ChangeWatch` says when something read from the model has changed, so it's only looked at then. A pipeline that's moved, but hasn't changed, is no longer laid out again.
- **New letters held up the view** for up to 1.5 seconds. Their distance fields are now worked out on all the processor's cores, in an atlas that both views share.
- **Labels cut short** were shaped again a letter at a time, and forgotten all at once. Both are kept while they're asked for (`RecentCache`).
- **Both renderers made new buffers each frame.** They use a `BufferPool` now, and `RecordMesh` compares records as bytes and tells RealityKit of a new size only when it has outgrown the last.

**What's left:**

- **RealityKit asks for the system's GPU about three times a frame** (`MTLCreateSystemDefaultDevice`), and each time waits for the window server: 0.1 ms when that's idle, 6 to 18 ms when it's busy, as it is on this Mac with three displays. It's most of what keeps the City under 60 Hz here, and nothing public avoids it. It's worth reporting to Apple.
- **With 400 pipelines in view, most of a frame is 8,800 short lines to the boundary,** each longer than the district it's drawn on. Leaving them out for districts that small would save more than half, but changes how the Flat view looks far out. The user chose to leave them as they are for now.
- **The module table doesn't stall the view.** It holds the main thread for at most 8 ms at once. The stalls seen in step 7 were the letters, and `sample` itself, which stops an app for most of a second as it starts. Watch for stalls by timing `describe_view` instead.

**The background** (`RealityStage/Background.swift`):

- **The stars are in the sky, not under the city.** The ground fades into a haze toward the horizon, in the colour of the Flat view's background, and past it is a dome of stars, which come up from far off, pass overhead and go behind. So they show only when the view is low, from about 70°; otherwise they aren't drawn at all. The settings for the Flat view's starfield hold for these too.
- **The grid is on the ground,** and lighter than it, as in the Flat view. Its dots keep their size on screen and thin out to every fifth as they come closer together, which each pixel works out for itself, so far ground has wider spaces than near.
- **The haze is a layer over the ground,** not the ground growing clear: however clear a lit material is, RealityKit has the sun glare on it at the horizon, so it ended in a bright edge.
- **The ground has a faint grain,** or its even, dark shades show as bands.

## Room for other visualisations

Added 1 December 2026. More visualisations are planned besides the Continuum: one with messages as the focus, and another with their contents. Switching between them flips the view 180° about a vertical, horizontal or diagonal axis, like turning over a card. This section doesn't build those visualisations. It leaves seams, so that each one is a new type and a menu item when its time comes.

### The seams

- **A visualisation turns the model into a snapshot.** A protocol in `Stage`, `Visualization`, takes what `CanvasMTKView` and the tools use of `ContinuumStage` today: `frame(at:viewSize:)`, `hit(along:)`, `hover`, `click`, `doubleClick`, `pan`, `zoom`, `fit`, `accessibilityItems()` and its camera. `ContinuumStage` is the first one. Each visualisation owns its camera, layout and level of detail.
- **What only some visualisations can do goes in small protocols of their own,** so one that can't edit doesn't carry stubs. The first is `TileEditing`: pressing and dragging tiles, and drops, which `pipelineStage(at:)` and `dragTile` do now. The shared pointer handling (step 6) asks for it with `as? TileEditing`.
- **Focus is shared, and richer than an address.** `ViewFocus` holds a `MeepAddress` and, optionally, a message (a probe's sample or a tracer) and a path into its contents. Each visualisation takes the focus when it comes in and hands it back when it goes, so flipping from a module shows that module's messages, and flipping from a message shows its contents. "Everything has a focus" (design, section 2) then holds across visualisations, as it already does across zoom levels.
- **Only the visualisation showing asks the hosts for anything.** `activate()` and `deactivate()` start and stop its asks, as `CodeLevel.startAskingForTimes` does. The Continuum's asks are the `shownAs` and `flowsShownAs` it sets now. During a flip, both visualisations are active.
- **Snapshots stay the one vocabulary.** A visualisation composes tiles, regions, wires, particles and text. When one needs something new, such as a bar, a node in a tree or a column of fields, that primitive is added to `StageSnapshot` and drawn by both renderers. With `CustomMaterial` (R1), `RealityStage` can share the Metal shaders' code, so a new primitive is written once for both.
- **The renderer and the visualisation are independent.** Flat or City is the renderer and the camera's tilt; Continuum, Messages or Contents is the visualisation. Any pairing works, and changing one keeps the other.
- **A `VisualizationHost` for each window** holds the visualisations, which one shows, the shared focus and any flip under way. The surfaces draw what it says, and the View menu, the tools and the breadcrumb read it. Visualisations register with it, so adding one touches that list and nothing else.

### The flip

- **It's composited, not built into either scene.** While the flip runs, both visualisations draw into textures: Metal as its readback already does, and RealityKit through `RealityRenderer`. A small Metal overlay draws the two textures as the faces of a card turning 180° in perspective. The face turning away darkens, and the back shows past 90°. Then the overlay goes, and the incoming visualisation's own surface shows. This works the same whichever renderer each side uses, and neither scene knows about the other.
- **The axis is an angle in the view's plane** (`FlipAxis`): 90° for vertical, 0° for horizontal, and 45° or 135° for the diagonals. It runs through the middle of the view, or through the focus.
- **Each pair of visualisations keeps its own axis (R7),** so people learn where each one sits:
  - **Continuum ↔ Messages:** about the vertical axis, turning sideways, as from a map to a timeline.
  - **Messages ↔ Contents:** about the horizontal axis, tipping down into the detail.
  - **Continuum ↔ Contents,** straight across: about the diagonal from top left to bottom right.
- **The direction means something.** Going deeper (Continuum → Messages → Contents) turns one way, and coming back turns the other, so it reads like turning a card over and back again.
- **Timing:** about 0.7 s, easing in and out like a card turned by hand. With Reduce Motion on, it's a crossfade.
- **Input** goes to neither visualisation during the flip, then to the incoming one. Pointer events during the flip are dropped.
- **The outgoing face freezes at its last frame,** and the City's face is paused while the flip runs, so only one RealityKit renderer draws at a time. Step 0 found a `RealityView` and a `RealityRenderer` drawing together fell to 34 and 25 frames a second. Keeping both faces live is only for Macs where a measurement shows two frames fit the display's budget; this is to be re-measured on Apple silicon before deciding for good.

### Where it goes in the order of work

- **After step 1:** the `Visualization` protocol, `TileEditing` and `ViewFocus`, with `ContinuumStage` conforming, before step 2 changes `ContinuumStage` heavily. The surfaces and `Assistant` talk to the protocol. Nothing looks different. **Done 26 December 2026,** in `Stage/Visualization.swift`:
  - **`hit` isn't in the protocol.** What can be hit differs by visualisation, and the surface needed it only to find a tile to drag, which is `TileEditing.pressTile(at:)` now. `PressedTile` carries the drag and the drop.
  - **The tools** ask the `Viewer` for its `visualization`. `describe_view` and the sidebar's note still describe the Continuum's own levels, flows and boundary, through `visualization as? ContinuumStage`; each new visualisation will need its own description (step 7).
  - **The Continuum hands back a message it can't show** with the focus it was given, until the view is about something else.
  - **`VisualizationHost` calls `activate()` and `deactivate()`,** since step 6.
- **With step 6:** `VisualizationHost`, with the shared pointer handling going through it. **Done.**
- **After step 6:** the flip, tested with a visualisation that exists only in the tests, such as a plain grid of labelled tiles, so it's ready before the first real one. It could wait for the first real one instead; the seams are what matter now.
- **In step 7 (done):** `describe_view` names the visualisation and `show` can take one. The tools' definitions list every visualisation the app has, fixed when it's built, so they never change within a conversation.

## What changes elsewhere

- **`CLAUDE.md`:** `RealityStage` joins the targets that import neither SwiftUI, AppKit nor UIKit. A rule: "Both renderers draw the same snapshot; nothing in `Stage` knows which one is drawing." And another: "A visualisation is a `Visualization` registered with the window's `VisualizationHost`; surfaces and tools talk to the protocol, never to `ContinuumStage` directly." And, from step 0: "`LowLevelMesh`es are written only through a command buffer, never from the CPU", and "Closures handed to RealityKit or Metal (`onComplete`, `addCompletedHandler`) are made in `nonisolated` functions; one written inside `@MainActor` code traps when RealityKit calls it on its own thread." `RealityStage` is in Swift 6's language mode, which catches most of those at compile time.
- **`Package.swift`:** the `RealityStage` target, depending on `Stage` and `MetalStage`, compiled with `-O` in debug as `MetalStage` is, and `RealityStageTests`.
- **`architecture-round-1.md`, section 11 (R3):** this becomes step 11, and the iPad moves to step 12.
- **The iPad** then needs only a surface of its own: `CityRenderer` and `CustomMaterial` run on iOS 18. Check whether its `RealityView` maps colours as the Mac's does before choosing it.

## Not in this plan

- **Buildings for each verb or inflection** (the October idea that a verb is a zone and an inflection a building that grows) are a theme's job, once tiles are meshes. They could be loaded as USDZ through `ModelEntity`, with the theme mapping each verb to a model.
- **visionOS,** until a newer version comes out (R1, R4). Then the `CustomMaterial`s need Shader Graph versions, since visionOS has no `CustomMaterial`, and the root's scale sets the Continuum to about a metre. Everything else in the plan runs there.
- **macOS 26 features**, until the design moves its baseline.

## Questions

- **R1. What are the future plans this is for?** Vision Pro, the city-builder look, or both? If visionOS doesn't matter, step 3's tiles and step 5's text could use `CustomMaterial` and reuse today's shaders almost unchanged, which is less work.

**Answer:** The city-builder look. Vision Pro can wait until it has caught up. Please use `CustomMaterial`.

- **R2. Should the Metal view stay for good, or go once City matches it?** I'd keep it. It's exact, cheap, and what the tests and pictures have been built on, and Flat is still the best way to read a pipeline.

**Answer:** Keep it.

- **R3. Where does this go in the order of work?** I'd make it step 11 and the iPad step 12, so the iPad starts with both views.

**Answer:** Before the iPad version.

- **R4. How big should the Continuum be on visionOS?** RealityKit sets no limit, and on the Mac and iPad the size makes no difference (step 3). On visionOS it could sit on a table, inside a volume of about a metre, or fill a room in an immersive space. Either is one setting, so this can wait until visionOS is built.

**Answer:**  In VisionOS it'll probably be a metre, but we won't build for VisionOS until later in the future when a new version of it is released.

- **R5. Should tile height carry data** (throughput, queue depth, handling time), or stay a fixed look for now?

**Answer:** Queue depth.

- **R6. Should City tilt as you zoom (step 6) by default,** or hold whatever pitch you choose?

**Answer:** Tilt on zoom.

- **R7. Which axis should each switch between visualisations flip about?** My suggestion: Continuum ↔ Messages about the vertical axis, turning sideways as if from a map to a timeline; Messages ↔ Contents about the horizontal axis, turning down into the detail; and a diagonal for jumping straight from the Continuum to Contents.

**Answer:** Your suggestion.
