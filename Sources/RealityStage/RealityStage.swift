import CoreGraphics
import Foundation
import Metal
import RealityKit
import Stage
import simd

/// Draws a ``StageSnapshot`` as a city, with RealityKit: tiles stand on the ground as tall as their queues, lit by a sun that
/// casts their shadows. Whatever shows it (a `RealityView`, or a ``RealityPicture``) adds ``root`` to its scene, looks through
/// ``camera``, and calls ``show(_:size:pixelScale:)`` before each frame.
///
/// RealityKit keeps its scene from frame to frame, while the snapshot is made anew. So this holds what it last drew, and
/// touches only what's different: a still pipeline costs nothing.
///
/// Making one compiles its materials, which takes a second or two, so it's made once and kept.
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
    private let ground: ModelEntity
    private let sun = DirectionalLight()
    private let queue: MTLCommandQueue
    private let kernels: Kernels
    private var materials: Materials
    private var tiles: [TileKind: RecordMesh<TileRecord>] = [:]
    private let plates: RecordMesh<PlateRecord>
    private let wires: RecordMesh<WireRecord>
    private var theme: Theme?

    /// How far the camera is from the middle of the view, in RealityKit's metres. The zoom changes the stage's size instead, so
    /// the shadows' reach and the nearest thing the camera sees hold at every zoom.
    static let viewingDistance: Float = 2

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw RealityStageError.noGPU }
        self.queue = queue
        kernels = try Kernels(device: device)
        materials = try Materials(device: device)
        plates = RecordMesh(kernel: kernels.plates, pattern: .quad, material: materials.plate, followsZoom: true)
        wires = RecordMesh(kernel: kernels.wires, pattern: .quad, material: materials.wire, followsZoom: true)
        // Far enough to pass for the horizon.
        ground = ModelEntity(mesh: .generatePlane(width: 400, depth: 400), materials: [materials.ground])
        camera.camera.fieldOfViewOrientation = .vertical
        plates.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 0))
        wires.entity.components.set(ModelSortGroupComponent(group: onTheGround, order: 1))
        world.children.append(contentsOf: [plates.entity, wires.entity])
        root.children.append(contentsOf: [world, ground, sun, camera])
    }

    /// The order what lies flat on the ground is drawn in, since it's too close together to go by its distance.
    private let onTheGround = ModelSortGroup(depthPass: nil)

    /// Brings the scene to what `snapshot` shows, for a view of `size` points with `pixelScale` pixels to a point.
    public func show(_ snapshot: StageSnapshot, size: CGSize, pixelScale: CGFloat) throws {
        guard size.width > 0, size.height > 0 else { return }
        if theme != snapshot.theme { adopt(snapshot.theme) }
        look(through: snapshot.camera, size: size)
        guard let commands = queue.makeCommandBuffer() else { throw RealityStageError.noGPU }
        let unitsPerPoint = Float(1 / snapshot.camera.scale)
        let placement = Placement(unitsPerPoint: unitsPerPoint, unitsPerPixel: unitsPerPoint / Float(pixelScale))

        let kinds = Dictionary(grouping: snapshot.tiles) { TileKind(shape: $0.shape, width: $0.frame.width, height: $0.frame.height, isGhost: $0.isGhost) }
        for kind in Set(kinds.keys).union(tiles.keys) {
            let records = (kinds[kind] ?? []).map { TileRecord($0, theme: snapshot.theme) }
            note(try mesh(for: kind, theme: snapshot.theme).show(records, placement: placement, bounds: BoundingBox(records), using: commands))
        }
        let plateRecords = snapshot.regions.map(PlateRecord.init) + snapshot.tiles.compactMap { PlateRecord(glowOf: $0, theme: snapshot.theme) }
        note(try plates.show(plateRecords, placement: placement, bounds: BoundingBox(plateRecords, unitsPerPoint: unitsPerPoint), using: commands))
        let wireRecords = (snapshot.wires + snapshot.arrows).flatMap { WireRecord.pieces(of: $0, theme: snapshot.theme) }
        note(try wires.show(wireRecords, placement: placement, bounds: BoundingBox(wireRecords, unitsPerPoint: unitsPerPoint), using: commands))
        commands.commit()
    }

    private func note<Record>(_ change: RecordMesh<Record>.Change) {
        switch change {
        case .none: break
        case .placed: work.placed += 1
        case .rebuilt: (work.rebuilt, work.placed) = (work.rebuilt + 1, work.placed + 1)
        }
    }

    private func mesh(for kind: TileKind, theme: Theme) throws -> RecordMesh<TileRecord> {
        if let known = tiles[kind] { return known }
        let prism = Prism(kind.shape, size: CGSize(width: kind.width, height: kind.height), cornerRadius: theme.tiles.cornerRadius(of: kind.shape))
        let made = RecordMesh<TileRecord>(
            kernel: kernels.tiles, pattern: try kernels.pattern(for: prism), material: kind.isGhost ? materials.ghost : materials.tile,
            followsZoom: kind.isGhost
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
        ground.model?.materials = [materials.ground]
        plates.material = materials.plate
        let light = theme.city.light
        sun.light = light.component
        sun.shadow = DirectionalLightComponent.Shadow(shadowProjection: .automatic(maximumDistance: Self.viewingDistance * 4), depthBias: 1)
        sun.look(at: .zero, from: light.direction, relativeTo: root)
    }

    /// Puts RealityKit's camera where the stage's is.
    private func look(through camera: Camera, size: CGSize) {
        let scale = Self.viewingDistance / Float(camera.distance(in: size))
        world.transform = Transform(
            scale: SIMD3(repeating: scale), translation: SIMD3(-Float(camera.center.x) * scale, 0, -Float(camera.center.y) * scale)
        )
        // From looking level up the page: down by all but the pitch, then round by the heading.
        let turn = simd_quatf(angle: -Float(camera.heading), axis: [0, 1, 0]) * simd_quatf(angle: Float(camera.pitch) - .pi / 2, axis: [1, 0, 0])
        self.camera.transform = Transform(rotation: turn, translation: turn.act([0, 0, Self.viewingDistance]))
        self.camera.camera.fieldOfViewInDegrees = Float(camera.fieldOfView * 180 / .pi)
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
