import CoreGraphics
import Foundation
import Metal
import MetalStage
import RealityKit
import Stage
import simd

/// Draws a ``StageSnapshot`` as a city, with RealityKit: tiles stand on the ground as tall as their queues, lit by a sun that
/// casts their shadows. Whatever draws it (``CityRenderer``) adds ``root`` to its scene, looks through ``camera``, and calls
/// ``show(_:size:pixelScale:)`` before each frame.
///
/// RealityKit keeps its scene from frame to frame, while the snapshot is made anew. So this holds what it last drew, and
/// touches only what's different: a still pipeline costs nothing.
///
/// Making one compiles its materials, which takes a second or so, off the main thread; it's made once and kept.
@MainActor
public final class RealityStage {
    /// Everything it draws, the light and the camera.
    public let root = Entity()
    public let camera = PerspectiveCamera()

    /// How often meshes have been made and written since it began, for tests and for measuring.
    public private(set) var work = Work()

    public struct Work: Sendable, Equatable {
        /// Meshes made anew, when there's more to draw than one had room for.
        public var rebuilt = 0
        /// Meshes written again by the GPU: something in them moved or changed its look, or the view zoomed.
        public var placed = 0
    }

    private struct TileKind: Hashable {
        var shape: TileShape
        var width: CGFloat
        var height: CGFloat
        var isGhost: Bool
    }

    /// What's on the stage, in its own units with x right and z down the page. Moved so the middle of the view is at the
    /// origin, where 32-bit numbers are finest, and sized so the camera is always as far from it.
    private let world = Entity()
    private let ground: RecordMesh<[GroundRecord]>
    private let haze: RecordMesh<[GroundRecord]>
    private let stars: RecordMesh<Sky>
    private let sun = DirectionalLight()
    private let queue: MTLCommandQueue
    private let kernels: Kernels
    private var materials: Materials
    private var tiles: [TileKind: RecordMesh<[TileRecord]>] = [:]
    private let plates: RecordMesh<[PlateRecord]>
    private let wires: RecordMesh<[WireRecord]>
    private let particles: RecordMesh<[ParticleInstance]>
    private let streams: RecordMesh<StreamBatch>
    /// What faces the camera with the text: meters, and the plates behind labels. Endpoints' markers are with them, though
    /// they lie on the ground, to be over the flows that end at them.
    private let signs: RecordMesh<[PlateRecord]>
    private let glyphs: RecordMesh<[GlyphInstance]>
    private let atlas: AtlasCopy
    private let pool: BufferPool
    /// Labels' colours as they're drawn, by what the stage has.
    private var labelColors: [StageColor: StageColor] = [:]
    private var theme: Theme?

    /// How far the camera is from the middle of the view, in RealityKit's metres. The zoom changes the stage's size instead, so
    /// the shadows' reach and the nearest thing the camera sees hold at every zoom.
    static let viewingDistance: Float = 2

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) async throws {
        guard let device, let queue = device.makeCommandQueue() else { throw RealityStageError.noGPU }
        self.queue = queue
        kernels = try await Kernels(device: device)
        atlas = try AtlasCopy(device: device)
        pool = BufferPool(device: device)
        materials = try await Materials(device: device, atlas: atlas.resource)
        plates = RecordMesh(kernel: kernels.plates, pattern: .quad, pool: pool, material: materials.plate, dependsOn: .zoom)
        wires = RecordMesh(kernel: kernels.wires, pattern: .quad, pool: pool, material: materials.wire, dependsOn: .zoom)
        // Their number is always changing, so there's room from the start.
        particles = RecordMesh(kernel: kernels.particles, pattern: .quad, pool: pool, material: materials.particle, dependsOn: .camera, leastRoom: 1024)
        streams = RecordMesh(kernel: kernels.streams, pattern: .quad, pool: pool, material: materials.particle, dependsOn: .camera, leastRoom: 1024)
        signs = RecordMesh(kernel: kernels.plates, pattern: .quad, pool: pool, material: materials.plate, dependsOn: .camera, leastRoom: 128)
        glyphs = RecordMesh(kernel: kernels.glyphs, pattern: .quad, pool: pool, material: materials.glyph, dependsOn: .camera, leastRoom: 2048)
        ground = RecordMesh(kernel: kernels.ground, pattern: .quad, pool: pool, material: materials.ground, dependsOn: .camera, leastRoom: 1)
        haze = RecordMesh(kernel: kernels.ground, pattern: .quad, pool: pool, material: materials.haze, dependsOn: .camera, leastRoom: 1)
        stars = RecordMesh(kernel: kernels.stars, pattern: .quad, pool: pool, material: materials.star, dependsOn: .camera)
        camera.camera.fieldOfViewOrientation = .vertical
        ground.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: -3))
        haze.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: -2))
        stars.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: -1))
        plates.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 0))
        wires.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 1))
        streams.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 3))
        particles.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 4))
        signs.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 5))
        glyphs.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 6))
        world.children.append(contentsOf: [ground.entity, haze.entity, stars.entity, plates.entity, wires.entity, streams.entity, particles.entity, signs.entity, glyphs.entity])
        root.children.append(contentsOf: [world, sun, camera])
    }

    /// The order the ground, the haze and the stars over it and what lies flat on it are drawn in, since it's too close together to go by its distance, then the
    /// particles, which go along it, and labels over them all. Tiles in front of any of them hide them.
    private let onTheGround = ModelSortGroup(depthPass: nil)

    /// Brings the scene to what `snapshot` shows, for a view of `size` points with `pixelScale` pixels to a point.
    public func show(_ snapshot: StageSnapshot, size: CGSize, pixelScale: CGFloat) throws {
        guard size.width > 0, size.height > 0 else { return }
        if theme != snapshot.theme { adopt(snapshot.theme) }
        let turn = look(through: snapshot.camera, size: size)
        guard let commands = queue.makeCommandBuffer() else { throw RealityStageError.noGPU }
        let placement = Placement(snapshot.camera, turn: turn, size: size, pixelScale: pixelScale), unitsPerPoint = placement.unitsPerPoint
        let theme = snapshot.theme

        let land = GroundRecord(snapshot.camera, theme: theme, pixelScale: pixelScale), around = snapshot.camera.center, away = placement.eye.w
        // From above it's all near, so there's no haze, and no sky to have stars in.
        let seesFar = snapshot.camera.sees(past: theme.city.ground.fadeFrom, in: size)
        note(try ground.show(placement: placement, using: commands, bounds: { _ in BoundingBox(around: around, reach: away * 8, height: unitsPerPoint) }) { $0.append(land) })
        note(try haze.show(placement: placement, using: commands, bounds: { _ in BoundingBox(around: around, reach: away * 8, height: unitsPerPoint) }) { records in
            if seesFar { records.append(land) }
        })
        note(try stars.show(placement: placement, using: commands, bounds: { _ in BoundingBox(around: around, reach: away * 50, height: away * 50) }) { sky in
            if seesFar { sky.show(snapshot) }
        })
        var kinds: [TileKind: [Int]] = [:]
        for (index, tile) in snapshot.tiles.enumerated() {
            kinds[TileKind(shape: tile.shape, width: tile.frame.width, height: tile.frame.height, isGhost: tile.isGhost), default: []].append(index)
        }
        for kind in Set(kinds.keys).union(tiles.keys) {
            note(try mesh(for: kind, theme: theme).show(placement: placement, using: commands, bounds: { BoundingBox($0) }) { records in
                for index in kinds[kind] ?? [] { records.append(TileRecord(snapshot.tiles[index], theme: theme)) }
            })
        }
        note(try plates.show(placement: placement, using: commands, bounds: { BoundingBox($0, unitsPerPoint: unitsPerPoint) }) { records in
            for region in snapshot.regions where region.anchor == nil { records.append(PlateRecord(region, theme: theme)) }
            for tile in snapshot.tiles { if let glow = PlateRecord(glowOf: tile, theme: theme) { records.append(glow) } }
        })
        note(try wires.show(placement: placement, using: commands, bounds: { BoundingBox($0, unitsPerPoint: unitsPerPoint) }) { records in
            for wire in snapshot.wires { WireRecord.add(wire, theme: theme, to: &records) }
            for arrow in snapshot.arrows { WireRecord.add(arrow, theme: theme, to: &records) }
        })
        // Under the tiles or over them, their places say which.
        note(try streams.show(placement: placement, using: commands, bounds: { BoundingBox($0, unitsPerPoint: unitsPerPoint) }) { batch in
            batch.add(snapshot.streams)
            batch.add(snapshot.overStreams)
        })
        note(try particles.show(placement: placement, using: commands, bounds: { BoundingBox($0, unitsPerPoint: unitsPerPoint) }) { records in
            for list in [snapshot.particles, snapshot.overParticles] { for index in list.indices { records.append(ParticleInstance(list[index])) } }
        })
        note(try signs.show(placement: placement, using: commands, bounds: { BoundingBox($0, unitsPerPoint: unitsPerPoint) }) { records in
            for region in snapshot.regions where region.anchor != nil { records.append(PlateRecord(region, theme: theme)) }
            for plate in snapshot.labelPlates { records.append(PlateRecord(plate, theme: theme)) }
        })
        note(try glyphs.show(placement: placement, using: commands, bounds: { BoundingBox($0) }) { records in
            records += atlas.glyphs(of: snapshot.texts.map { readable($0, theme: theme) })
        })
        try atlas.update(using: commands)
        commands.commit()
    }

    /// The same text in a colour that's easy to read on the city's ground.
    private func readable(_ text: StageText, theme: Theme) -> StageText {
        var text = text
        let solid = text.color.with(alpha: 1)
        let color = labelColors[solid] ?? theme.onCityGround(text: solid)
        labelColors[solid] = color
        text.color = color.with(alpha: text.color.w)
        return text
    }

    private func note<Records>(_ change: RecordMesh<Records>.Change) {
        switch change {
        case .none: break
        case .placed: work.placed += 1
        case .rebuilt: (work.rebuilt, work.placed) = (work.rebuilt + 1, work.placed + 1)
        }
    }

    private func mesh(for kind: TileKind, theme: Theme) throws -> RecordMesh<[TileRecord]> {
        if let known = tiles[kind] { return known }
        let prism = Prism(kind.shape, size: CGSize(width: kind.width, height: kind.height), cornerRadius: theme.tiles.cornerRadius(of: kind.shape))
        let made = RecordMesh<[TileRecord]>(
            kernel: kernels.tiles, pattern: try kernels.pattern(for: prism), pool: pool, material: kind.isGhost ? materials.ghost : materials.tile,
            dependsOn: kind.isGhost ? .zoom : .none
        )
        if kind.isGhost { made.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 2)) }
        tiles[kind] = made
        world.addChild(made.entity)
        return made
    }

    /// Takes up a theme: the light, and what the materials take from it. Tiles are made again, since their corners may differ.
    private func adopt(_ theme: Theme) {
        self.theme = theme
        materials.adopt(theme)
        for mesh in tiles.values { mesh.entity.removeFromParent() }
        tiles = [:]
        (ground.material, haze.material) = (materials.ground, materials.haze)
        labelColors = [:]
        (plates.material, signs.material, glyphs.material) = (materials.plate, materials.plate, materials.glyph)
        (particles.material, streams.material) = (materials.particle, materials.particle)
        let light = theme.city.light
        sun.light = light.component
        sun.shadow = DirectionalLightComponent.Shadow(shadowProjection: .automatic(maximumDistance: Self.viewingDistance * 4), depthBias: 1)
        sun.look(at: .zero, from: light.direction, relativeTo: root)
    }

    /// Puts RealityKit's camera where the stage's is, and gives how it's turned from looking level up the page.
    private func look(through camera: Camera, size: CGSize) -> simd_quatf {
        let scale = Self.viewingDistance / Float(camera.distance(in: size))
        world.transform = Transform(
            scale: SIMD3(repeating: scale), translation: SIMD3(-Float(camera.center.x) * scale, 0, -Float(camera.center.y) * scale)
        )
        // Down by all but the pitch, then round by the heading.
        let turn = simd_quatf(angle: -Float(camera.heading), axis: [0, 1, 0]) * simd_quatf(angle: Float(camera.pitch) - .pi / 2, axis: [1, 0, 0])
        self.camera.transform = Transform(rotation: turn, translation: turn.act([0, 0, Self.viewingDistance]))
        self.camera.camera.fieldOfViewInDegrees = Float(camera.fieldOfView * 180 / .pi)
        return turn
    }
}

extension Placement {
    /// How `camera` sees the stage, when `turn` is how it's turned from looking level up the page.
    init(_ camera: Camera, turn: simd_quatf, size: CGSize, pixelScale: CGFloat) {
        unitsPerPoint = Float(1 / camera.scale)
        unitsPerPixel = unitsPerPoint / Float(pixelScale)
        let away = Float(camera.distance(in: size))
        (right, up, back) = (SIMD4(turn.act([1, 0, 0]), 0), SIMD4(turn.act([0, 1, 0]), 0), SIMD4(turn.act([0, 0, 1]), 0))
        eye = SIMD4(SIMD3(Float(camera.center.x), 0, Float(camera.center.y)) + turn.act([0, 0, away]), away)
    }
}

extension CityLook.Light {
    /// Where the sun is from the middle of the view.
    var direction: SIMD3<Float> {
        let (bearing, elevation) = (Float(bearing), Float(elevation))
        return [sin(bearing) * cos(elevation), sin(elevation), -cos(bearing) * cos(elevation)]
    }

    /// Bright enough that something level and in the sun has its own colour, as on a map, once what comes from everywhere is
    /// added: the sun strikes it at an angle.
    var component: DirectionalLightComponent {
        DirectionalLightComponent(
            color: .init(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1),
            intensity: Self.fullIntensity * strength / max(sin(Float(elevation)), 0.05)
        )
    }

    /// The intensity that gives a matt surface facing the light all of its colour, as measured seen from above with colours as
    /// dark as the theme's: RealityKit's lights are in lux, through an exposure it doesn't say, and it lights pale ones a
    /// little more. `RealityStageTests` checks it.
    static let fullIntensity: Float = 2750
}
