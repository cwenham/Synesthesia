# RealityKit renderer: step 0 spike

Written 4 December 2026. Answers the questions under "0. Spike" in [realitykit-renderer.md](realitykit-renderer.md). The code is throwaway, in `Sources/RealityKitSpike` (an executable target added to `Package.swift`), and isn't committed. Neither are the pictures this links to, which are beside the code in the spike's worktree, on `claude/realitykit-spike-42894a`. Build it with `swift build -c release --product RealityKitSpike`, then run `.build/release/RealityKitSpike <mode>`; its `main.swift` lists the modes. The pictures are in `realitykit-spike/` there.

## The Mac, and how far to trust the numbers

- **iMac Pro (iMacPro1,1): Intel Xeon W-2140B (8 cores) and an AMD Radeon Pro Vega 56 with its own 8 GB.** macOS 15.8.3, Xcode 26.3 (SDK 26.2). It isn't Apple silicon. The GPU is discrete, so Metal buffers are `.managed`, not shared, which matters for `LowLevelMesh` (see item 1).
- **Its displays run at 60 Hz** (the 5K panel and a 1080p one). Nothing here can show 120 Hz. So "does it hold 120 Hz" is answered by frame cost against the 8.3 ms budget, measured offscreen where nothing waits for the display, and by whether the window holds 60.
- **The Mac was busy for part of the session.** During the first on-screen runs the load average passed 600 (Autodesk Fusion, a Notes widget and Safari's content blocker loader each using a whole core), and frame rates halved. The numbers below come from a batch that waited for a load average under 8 before each run, and ran twice; the two rounds agree to within about 20%. Other apps still kept the GPU 0 to 30% busy.
- **CPU time** is measured with `CACurrentMediaTime` around RealityKit's calls. **GPU time** is from `MTLCommandBuffer.gpuStartTime`/`gpuEndTime` for our own kernels. RealityKit doesn't expose its own command buffers to `RealityView` or `RealityRenderer`, and ARView's post-process callback, which would, traps on this Mac (item 6), so RealityKit's GPU cost is the time from submitting a frame to its completion, with nothing else in flight.

## Answers

### 1. `CustomMaterial` from source: yes, with our own declarations in place of RealityKit's header

- **`#include <RealityKit/RealityKit.h>` fails at run time:** "'RealityKit/RealityKit.h' file not found". The header is only in Xcode's SDK, not on the system.
- **A prelude of our own works.** RealityKit's surface-shader API is a set of `[[visible]]` functions (`realitykit::surface::api::uv2(thread surface_data_t&)` and so on) that RealityKit links in when it builds the material's pipeline. About 40 lines declaring the ones we use, with the same namespaces, types and address spaces, mangle the same way. With that prelude in front of the source string, `device.makeLibrary(source:)` compiles, and `CustomMaterial(surfaceShader:lightingModel:)` builds from that library and draws. It's in `rkPrelude` in the spike's `Shaders.swift`.
  - **Timings:** the library compiles in 2 ms (270 ms the first time on a cold Metal cache). Each `CustomMaterial` takes 120 to 850 ms to make, and the first frame that uses it 50 to 600 ms: RealityKit compiles its pipeline then.
  - **The risk:** it depends on our copies of RealityKit's declarations matching the functions it links in. Those are declared in the SDK's public header, not private, and a `.metallib` depends on them just the same (below). If they change, making the material fails with a link error. It doesn't draw wrongly in silence. A test that draws a known colour through `RealityRenderer` and checks the pixel would catch it.
- **The `.metallib` route works too** (tried later the same day, once the Metal Toolchain was installed). The same shaders, compiled with `#include <RealityKit/RealityKit.h>` by `xcrun -sdk macosx metal -c … -mmacosx-version-min=15.0` and `xcrun metallib`, load with `makeLibrary(URL:)` and draw. A shader written as Apple's samples write them, with the header's accessors (`params.geometry().uv2()`, `params.surface().set_emissive_color(…)`), draws the same: [material-metallib-channels_public.png](realitykit-spike/material-metallib-channels_public.png). Run with `SPIKE_SHADERS=metallib`, every experiment takes its materials from the `.metallib`:
  - **The pictures are identical.** All 15 the particles, tiles and text experiments save (moving and settled tiles included) match the run-time versions pixel for pixel, as does the material test.
  - **Frames cost the same.** Particles at 1080p, 2 in flight: 7.7 ms a frame from the `.metallib`, 8.0 ms from source. The tile runs swung 2 to 4 times between rounds, in both directions, because other apps had the load average at 10 to 21, so they say nothing either way; nothing in the drawing differs to make them differ.
  - **It saves no time at run time.** Loading the `.metallib` takes 0.6 to 0.9 ms against 1.7 to 2.1 ms for compiling the source (Metal caches it). Making each material takes the same either way (channels 170 to 300 ms, particles 26 to 45 ms, merged tiles 41 to 69 ms, glyphs 16 to 30 ms, three fresh processes each), because RealityKit builds its own pipeline then. The 5 s seen once for the first material from a fresh `.metallib` was a cold cache on a busy machine (load 23), and didn't recur.
  - **It doesn't remove the risk of the prelude.** The header's accessors are inline wrappers around the very `[[visible]]` functions in `realitykit::surface::api` that our prelude declares (`RK_API` is `[[visible]]`), so a `.metallib` links against the same symbols when the material is made. The prelude only copies declarations that the SDK publishes.
  - **What the build would need:** the Metal Toolchain component on every machine that builds (`xcodebuild -downloadComponent MetalToolchain`); a step in `scripts/build-app.sh` that runs `xcrun metal` and `xcrun metallib` and copies the result into `Contents/Resources`; and a way for `swift test` to get it, since SwiftPM only copies a `.metal` resource into the bundle without compiling it (checked with a scratch package: `makeDefaultLibrary(bundle: .module)` finds no library). The shaders shared with `MetalStage` would have to move from Swift strings into `.metal` files, or the script would have to write them out.
- **Extra per-vertex channels: yes.** A `LowLevelMesh` attribute with semantic `.uv2` to `.uv7` arrives in the surface shader as a `float4` (`uv2()` … `uv7()`, macOS 15). `uv0` and `uv1` are `float2`. Picture: [material-ownPrelude.png](realitykit-spike/material-ownPrelude.png). The left quad takes its colour from uv2 and its stripes from uv3. The right quad's colour, (0.1, 0.6, 1.0) in uv2, comes out as exactly sRGB (89, 203, 255).
- **Found along the way:**
  - **An unlit `CustomMaterial` ignores `set_base_color`;** what shows is `set_emissive_color`. With base colour only, everything drew black.
  - **`RealityRenderer` tone-maps by default,** so 1.0 came out as 213/255. With `cameraSettings.isToneMappingEnabled = false`, colours are exact.
  - **`fwidth` works in surface shaders,** so the distance-field edges can take their pixel size from the screen, as they need to once the view tilts.
  - **On this Mac, writing a `LowLevelMesh` from the CPU does nothing.** `replaceUnsafeMutableBytes` and `replaceUnsafeMutableIndices` leave it drawing nothing, even with RealityKit's own `UnlitMaterial`. The mesh's buffers are `.managed`, and those calls never reach the GPU. Writing through a command buffer works: `replace(bufferIndex:using:)` and `replaceIndices(using:)`, filled by a blit from a shared buffer or by a kernel. Apple silicon probably doesn't have the problem, but the command-buffer path works on both. A `MeshDescriptor` mesh is fine.

### 2. Particles: about 0.1 ms on the GPU to move 50,000; the window holds 60 Hz except at full 5K size

50,000 camera-facing quads (200,000 vertices) in one `LowLevelMesh`. A compute kernel compiled at run time rewrites every vertex each frame through `replace(bufferIndex:using:)`, and one unlit `CustomMaterial` draws `particle_fragment`'s four styles from uv2 (colour) and uv3 (position in the quad, and style). Picture: [particles-50k-later.png](realitykit-spike/particles-50k-later.png).

| | Measured |
|---|---|
| The kernel on the GPU | 0.07 ms (p50), 0.09 ms (p95) |
| Encoding it on the CPU | 0.03 ms |
| A whole frame offscreen, 1920×1080, nothing else in flight | 2.4 ms (p50), 3.0 ms (p95) |
| Of that, CPU in `updateAndRender` | 0.4 ms |
| Offscreen, 2 frames in flight, 1920×1080 | 1.6 ms a frame (about 600 frames/s) |
| A whole frame offscreen, 3200×2000 (the window's pixels) | 5.0 ms |
| `RealityView`, 1600×1000 pt window (3200×2000 px), 60 Hz display | 50 to 54 updates/s; 31 to 69 of about 420 frames late; CPU 26% of a core |
| `RealityView`, 800×500 pt window | 60 updates/s, none late; CPU 15% |
| `RealityView`, same window, empty scene | 60 updates/s, none late |
| `ARView` (non-AR), 1600×1000 pt window | 57 updates/s, 10 late |
| Memory | +15 MB footprint for the scene |

- **120 Hz: very likely on Apple silicon, not shown here.** Moving the particles costs almost nothing. RealityKit's frame at 1080p fits the 8.3 ms budget three times over. At the full 5K window, though, the on-screen view misses some 60 Hz frames, while the same scene offscreen at the same size costs 5 ms. Drawing to the screen costs more than `RealityRenderer`'s frame at the same size. I couldn't see why without RealityKit's command buffers, so Instruments' Metal System Trace is the tool to use on the Macs this is aimed at.
- **The kernel spikes to 10 ms of CPU now and then, at the start of a frame.** The main thread was busy. RealityKit's update and ours share it.

### 3. Text: yes, sharp at every zoom and tilt tried

The Metal stage's `GlyphAtlas` (copied into the spike unchanged) is blitted into a `LowLevelTexture` (r8Unorm, 2048²), made into a `TextureResource`, and set as the `CustomMaterial`'s `custom.texture`. Glyph quads from Core Text go into one `LowLevelMesh`, with the atlas position in uv0, the colour in uv2 and the spread in uv3. The surface shader is `glyph_fragment`'s threshold, with one change: the pixel's size in distance-field texels comes from `fwidth(distance)`, not from `pixelsPerTexel` worked out on the CPU, so it holds when the text is tilted.

- **Flat, close and far:** sharp from glyphs about 15 px tall up to about 400 px, with only the slight rounding of corners a 48-pixel-to-the-em field gives. See [text-flat-close.png](realitykit-spike/text-flat-close.png), [text-flat-far.png](realitykit-spike/text-flat-far.png) and [text-very-close.png](realitykit-spike/text-very-close.png).
- **Tilted 30° and 60°:** sharp, in perspective. See [text-tilt-30.png](realitykit-spike/text-tilt-30.png) and [text-tilt-60.png](realitykit-spike/text-tilt-60.png).
- **At a grazing angle,** flat text squashes to slivers that can't be read ([text-grazing.png](realitykit-spike/text-grazing.png)). Standing text stays sharp. This bears out step 5's plan to turn labels towards the camera as the view tilts.
- **One thing to carry over:** take each `CTRun`'s own font for its glyphs. Core Text substitutes fallback fonts for characters such as ▸ and →, and their glyph numbers belong to the fallback font. The spike first drew them from the requested font and got "ậ" and "ẁ".

### 4. Tiles: merge them; 2,000 entities cost far too much CPU

The same 2,000 rounded prisms (141 vertices each, built from one outline) were drawn three ways, with a lit `CustomMaterial` drawing the face's outline and darker sides. Pictures: [tiles-entities.png](realitykit-spike/tiles-entities.png) and [tiles-merged.png](realitykit-spike/tiles-merged.png) look the same. [tiles-merged-moving.png](realitykit-spike/tiles-merged-moving.png) is after the heights changed.

| Offscreen, 1920×1080 | 2,000 entities, a material each | 2,000 entities, one material | One merged `LowLevelMesh` |
|---|---|---|---|
| CPU in `updateAndRender`, still | 7.8 to 8.2 ms | 7.3 to 11.5 ms | 0.6 ms |
| A whole frame alone, still | 25 ms | 24 to 36 ms | 3.0 ms (p50); a 27 ms stall about 1 frame in 20 |
| 2 frames in flight, still | 15 to 18 ms a frame | 13 to 26 ms | 3.5 ms |
| Every height changing each frame | 19 to 24 ms a frame (setting 2,000 `scale.y` takes 5 ms of CPU) | 24 to 27 ms | 4.4 to 5.5 ms a frame; the height kernel takes 0.32 ms on the GPU |
| Memory | +140 MB footprint, +258 MB Metal | +11 MB, +0 MB | +40 MB, +41 MB |
| Built in | 300 to 350 ms | 85 to 130 ms | 55 ms |

| On screen, 1600×1000 pt `RealityView` | Entities, a material each | Merged |
|---|---|---|
| Updates/s, 60 Hz display, heights changing each frame (entities) or still (merged) | 39 to 40, half the frames late; CPU 124 to 143% | 55 to 59; 60 at 800×500 pt |

- **Entities cost about 4 µs of CPU each per frame** inside RealityKit, even when nothing moves, so 2,000 use the whole 8.3 ms. The 10,000 of step 8 are out of reach.
- **A material instance for each entity** adds about 70 KB of memory and 130 KB of Metal memory per tile, but no CPU.
- **A merged mesh costs almost nothing.** Its heights can change every frame with a kernel like the particles', which writes each tile's top from a buffer of heights.
- **A stall now and then:** the merged mesh's p95 of 27 ms, about one frame in 20 when frames are drawn one at a time, looks like RealityKit's own periodic work. It's worth watching in step 8.

### 5. Offscreen pictures: yes

- **How:** `RealityRenderer` with a `PerspectiveCamera` as its `activeCamera` and a `DirectionalLight` draws into a `.private` `bgra8Unorm_srgb` texture through `CameraOutput(.singleProjection(colorTexture:))`. A blit copies it into a shared buffer, which becomes a `CGImage` and then a PNG. Every picture in this note was made that way (`Offscreen` in `Support.swift`).
- **The first frame with a new material takes 50 to 600 ms,** so tests should draw a couple of frames before saving.
- **`onComplete` arrives on the main thread.** A test or tool must wait for it asynchronously: blocking the main thread on it deadlocks.

### 6. Input on the Mac: yes, an `NSView` laid over the `RealityView` gets everything; `ARView` isn't needed

- **The setup:** a container `NSView` holds an `NSHostingView` of the `RealityView`, with a transparent `NSView` above it. The window's hit-test lands on the overlay. Mouse down, drags, up, right-click and the scroll wheel, sent through `NSWindow.sendEvent` as AppKit routes real events, all reached the overlay.
- **With `ARView` underneath instead,** the overlay got everything and `ARView` itself got none.
- **Pinch and rotate can't be made by hand.** AppKit sends them to the same hit-tested view as the scroll wheel, so they should behave the same. To confirm with a trackpad, run this and pinch or rotate over the window: it logs each kind of event it gets.

  ```bash
  SPIKE_STAY=1 .build/release/RealityKitSpike window realityview particles --input --seconds 3
  ```
- **The camera:** `RealityView` on the Mac uses a `PerspectiveCamera` entity added to its content, with `content.camera = .virtual`. Both `RealityView`'s content and `ARView` can project and cast rays, but the plan's own rays (`Camera.ray(through:)`) are all the overlay needs.
- **`ARView` has no advantage here,** and its `renderCallbacks` setter traps (SIGILL inside RealityKit) on this Mac however it's set. It held 57 to 60 updates/s, like `RealityView`.

### 7. Drawing both sides of a flip: no, not on this Mac

A `RealityRenderer` was driven by a 120 Hz timer into a 3200×2000 texture, with its own 50,000 particles, while the `RealityView` window drew.

| | `RealityView` updates/s (60 Hz display) | Offscreen frames/s (asked for 120) |
|---|---|---|
| Window drawing particles, offscreen particles | 34 | 24 to 25 (33 ms from submit to completion) |
| Window empty, offscreen particles | 46 to 49 | 49 to 62 |
| For comparison: offscreen particles alone at 3200×2000 | | 5.0 ms a frame, so about 200/s |

- **Two RealityKit renderers at once do much worse than the sum of their costs,** about 10 ms of GPU between them. Both drop below 60, and the offscreen one reaches a fifth of what it does alone.
- **They share the main thread,** for `updateAndRender`, `RealityView`'s update and our kernels, and probably RealityKit's renderer too.

## What the plan should change

- **R1, `CustomMaterial` from source (steps 3 to 5):**
  - Compile surface shaders at run time, with our own prelude of RealityKit's `[[visible]]` functions in front of `MetalStage`'s shared code. `build-app.sh` needs no Metal step.
  - Add a `RealityStageTests` test that draws a material reading uv2 and uv3 through `RealityRenderer` and checks the exact pixel colours, so a change to RealityKit's internal names fails loudly.
  - Keep the `.metallib` route (above) as the fallback. It draws identically and is no faster, but needs the Metal Toolchain on every machine that builds, a step in `build-app.sh`, and its own way into `swift test`; it would only be worth that if the prelude stopped linking.
- **Unlit materials write `emissive_color`,** not base colour.
- **`RealityRenderer` and the view turn tone mapping off,** so theme colours match the Metal stage's exactly. I checked `RealityRenderer`'s colours by pixel. `RealityView`'s looked a little dimmer in a screenshot, and its tone mapping is still to be checked.
- **Distance-field edges in surface shaders take their pixel size from `fwidth`,** not from `pixelsPerTexel` or `pixel(u)` worked out on the CPU. Step 5 drops `pixelsPerTexel` from the glyph data.
- **Every `LowLevelMesh` is written through a command buffer**:
  - `replace(bufferIndex:using:)` and `replaceIndices(using:)`, filled by a blit or a kernel;
  - never `replaceUnsafeMutableBytes`, `withUnsafeMutableBytes` or `replaceUnsafeMutableIndices`.

  This deserves a line in `CLAUDE.md`'s rules once `RealityStage` exists.
- **Step 3, tiles:**
  - Tiles of one shape are merged into one `LowLevelMesh` from the start, not as step 8's fallback. Districts are split further if one mesh gets too large.
  - "A tile's height is its entity's scale" becomes: a buffer holds each tile's height, and a kernel writes the tops into the mesh when heights change.
  - Each tile's look (role colour, hover, selection, ghosting, the failure flash) goes in per-vertex channels (uv2 to uv7) or a per-tile buffer the kernel copies into them, not in material parameters, since a merged mesh has one material.
  - The reconciler then diffs tiles into buffers. It rebuilds a shape's mesh only when tiles come or go, and otherwise rewrites channels.
  - `RealityStage` has no entity per tile. Hit-testing stays the stage's own (`hit(along:)`), as the plan already has it.
- **Step 3, test:** "counts the entities added, changed and removed" becomes counts of mesh rebuilds and buffer rewrites.
- **Step 4, particles,** stands as planned:
  - Pass the camera's right and up vectors to the kernel each frame.
  - Streaks need their screen-space direction, not the camera's right as in the spike.
  - Wind quads anticlockwise as the camera sees them, or set `faceCulling = .none`; the spike's first particles were culled.
- **Any data the CPU writes for a kernel needs a buffer for each frame in flight,** or a ring of them.
- **Threads, a rule for `RealityStage`:** closures handed to RealityKit or Metal (`onComplete`, render callbacks, `addCompletedHandler`) are made in `nonisolated` functions. A closure written inside `@MainActor` code traps (SIGILL) when RealityKit calls it on its own thread; the spike hit this three times. `RealityRenderer` calls `onComplete` on the main thread, so nothing may block the main thread waiting for it.
- **Making materials is slow** (120 to 850 ms each, plus up to 600 ms for the first frame). Make `RealityStage`'s materials once, when the City view is first chosen, before its first frame, perhaps with `CustomMaterial`'s async `Program` initialiser. Then switching views doesn't stall.
- **Step 6:** the surface is an `NSView` container with the `RealityView`'s `NSHostingView` and the shared pointer-handling `NSView` above it. No `ARView`.
- **The flip:**
  - Don't draw the `RealityView` and a `RealityRenderer` at the same time. During a flip, hide or pause the `RealityView`, so only the two faces' textures are drawn: RealityKit's through `RealityRenderer`, the Metal stage's through its readback.
  - Make "the outgoing face freezes at its last frame" the default, not the fallback. Keep both faces live only where a measurement shows two frames fit the display's budget.
  - Re-measure on Apple silicon before deciding for good.
- **Step 8 and the 120 Hz goal:**
  - Measuring needs a 120 Hz Mac (an Apple-silicon MacBook Pro or a ProMotion display). Add "profile with Metal System Trace" to step 8, since RealityKit's own GPU time can't be read from code.
  - On this iMac Pro the City view at full 5K window size mostly holds 60 Hz, but not always, while the same frames offscreen cost 3 to 5 ms. So a 60 Hz target is realistic on Intel Macs. Whether 120 Hz holds on the target Macs is still open.
- **Package and targets:**
  - `RealityStage` will be under Swift 6's language mode, as the other targets are, which catches most of the isolation traps above at compile time. The spike used Swift 5 mode to save time and hit them at run time.
  - No `Package.swift` change is needed beyond the planned target.
