import CoreGraphics
import MetalStage
import RealityKit
import Stage
import simd

// What the kernels read, laid out to match them.

struct TileRecord: Equatable, Record {
    var face: SIMD4<Float>
    var side: SIMD4<Float>
    var line: SIMD4<Float>
    var center: SIMD2<Float>
    var extent: SIMD2<Float>
    var height: Float
    var radius: Float
    var inset: Float
    var width: Float
    var dashLength: Float
    var dashShare: Float
    var bevel: Float
    var foot: Float
    var shape: Int32
    var flags: Int32
    var firstStorey: Float
    var storey: Float
    var storeyLine: Float
    // Spelt out, so every byte is set and records can be compared as bytes.
    var padding0: Float = 0
    var padding1: Float = 0
    var padding2: Float = 0
    var storeyGlow: SIMD4<Float>

    init(_ tile: StageTile, theme: Theme) {
        let (look, city, background) = (theme.tiles, theme.city.tiles, theme.canvas.background)
        // Failing turns all of it toward red for a moment.
        let color = tile.color.mixed(with: theme.colors.error, by: tile.flash)
        face = background.mixed(with: color, by: city.face + tile.flash * look.flashFaceTint).with(alpha: tile.isGhost ? look.ghostFaceOpacity : 1)
        side = background.mixed(with: color, by: city.side).with(alpha: 1)
        line = color
        center = SIMD2(Float(tile.frame.midX), Float(tile.frame.midY))
        extent = SIMD2(Float(tile.frame.width / 2), Float(tile.frame.height / 2))
        height = Float(tile.height)
        radius = look.cornerRadius(of: tile.shape)
        inset = look.bevelInset
        width = look.outlineWidth * (tile.isSelected ? look.selectedOutlineScale : 1)
        dashLength = max(look.ghostDashLength, 0.5)
        dashShare = look.ghostDashDuty
        bevel = look.bevelOpacity
        foot = city.footOpacity
        // The first is above what a tile with nothing waiting has.
        (firstStorey, storey, storeyLine) = (Float(theme.city.baseHeight), Float(theme.city.storey), city.storeyOpacity)
        storeyGlow = tile.storeyGlow
        shape = tile.shape.rawValue
        flags = (tile.isSelected ? 2 : 0) | (tile.isGated ? 16 : 0) | (tile.isDenying ? 32 : 0) | (tile.isCopy ? 64 : 0)
    }
}

extension Theme.Tiles {
    func cornerRadius(of shape: TileShape) -> Float { shape == .rectangle ? cornerRadius : triangleCornerRadius }
}

struct PlateRecord: Equatable, Record {
    var fill: SIMD4<Float>
    var stroke: SIMD4<Float>
    var center: SIMD2<Float>
    var extent: SIMD2<Float>
    var radius: Float
    var width: Float
    var glow: Float
    var reach: Float
    var shape: Int32
    /// 1 dashed, 2 only a glow, 4 facing the view.
    var flags: Int32
    /// What it turns about, if it faces the view.
    var anchor = SIMD2<Float>()

    init(_ region: StageRegion, theme: Theme) {
        fill = theme.city.onGround(region.fill, over: theme.canvas.background)
        stroke = region.stroke
        center = SIMD2(Float(region.frame.midX), Float(region.frame.midY))
        extent = SIMD2(Float(region.frame.width / 2), Float(region.frame.height / 2))
        radius = Float(region.cornerRadius)
        width = region.strokeWidth
        glow = max(region.glow, region.isHovered ? 0.35 : 0, region.isSelected ? 0.6 : 0)
        reach = 12
        shape = TileShape.rectangle.rawValue
        flags = (region.isDashed ? 1 : 0) | (region.anchor == nil ? 0 : 4)
        if let place = region.anchor { anchor = SIMD2(place) }
    }

    /// The glow on the ground round a tile that's hovered over, selected or failing; nil if it has none.
    init?(glowOf tile: StageTile, theme: Theme) {
        let look = theme.tiles
        glow = (tile.isHovered ? look.hoverGlow : 0) + (tile.isSelected ? look.selectedGlow : 0) + tile.flash * look.flashGlow
        guard glow > 0 else { return nil }
        fill = .zero
        stroke = tile.color.mixed(with: theme.colors.error, by: tile.flash).with(alpha: 1)
        center = SIMD2(Float(tile.frame.midX), Float(tile.frame.midY))
        extent = SIMD2(Float(tile.frame.width / 2), Float(tile.frame.height / 2))
        radius = look.cornerRadius(of: tile.shape)
        width = 0
        reach = look.glowReach
        shape = tile.shape.rawValue
        flags = 2
    }
}

/// One straight piece of a wire.
struct WireRecord: Equatable, Record {
    var color: SIMD4<Float>
    var a: SIMD2<Float>
    var b: SIMD2<Float>
    var heightA: Float = 0
    var heightB: Float = 0
    var width: Float
    var along: Float = 0
    var dashLength: Float = 0
    var dashShare: Float = 1
    var dashInPixels: Int32 = 0
    var padding: Float = 0

    /// Adds a wire's pieces, over those of its casing if it has one, as the Metal stage draws it.
    static func add(_ wire: StageWire, theme: Theme, to records: inout [WireRecord]) {
        let look = theme.wires
        let usual = wire.width ?? look.width
        let width = wire.isHovered ? max(look.hoveredWidth, usual + 1.2) : usual
        let own = theme.onCityGround(line: wire.color)
        let color = wire.isHovered ? own.mixed(with: theme.colors.highlight, by: look.hoverLighten) : own
        let casing = wire.casing.map { (width: width + $0.width * 2, color: theme.city.onGround($0.color, over: theme.canvas.background)) }
        let count = max(wire.points.count - 1, 0)
        func piece(_ index: Int) -> WireRecord {
            WireRecord(
                color: color, a: SIMD2(wire.points[index]), b: SIMD2(wire.points[index + 1]),
                heightA: Float(wire.height(at: wire.lengths[index])), heightB: Float(wire.height(at: wire.lengths[index + 1])),
                width: width, along: Float(wire.lengths[index])
            )
        }
        if let look = wire.casing, let casing {
            for index in 0..<count where wire.lengths[index] >= look.inset && wire.lengths[index + 1] <= wire.length - look.inset {
                var edge = piece(index)
                (edge.color, edge.width) = (casing.color, casing.width)
                records.append(edge)
            }
        }
        for index in 0..<count { records.append(piece(index).dashed(as: wire.kind, theme: theme)) }
    }

    private func dashed(as kind: StageWire.Kind, theme: Theme) -> WireRecord {
        var piece = self
        switch kind {
        case .main, .flow: break
        case .errors, .backward: (piece.dashLength, piece.dashShare) = (max(theme.wires.dashLength, 0.5), theme.wires.dashDuty)
        case .declared: (piece.dashLength, piece.dashShare, piece.dashInPixels) = (theme.flows.dashLength, theme.flows.dashDuty, 1)
        }
        return piece
    }
}

extension SIMD2<Float> {
    init(_ point: CGPoint) { self.init(Float(point.x), Float(point.y)) }
}

/// The box in the scene, x and z on the ground and y up, round things on the stage.
extension BoundingBox {
    init(_ tiles: [TileRecord]) {
        self = tiles.reduce(into: .empty) { $0.add($1.center, reach: $1.extent, from: 0, to: $1.height + 1) }
    }

    /// With room for the outlines and glows, whose size follows the zoom: this is only for leaving out what's out of sight.
    init(_ plates: [PlateRecord], unitsPerPoint: Float) {
        self = plates.reduce(into: .empty) { box, plate in
            let reach = plate.extent + plate.reach * 4 * Swift.max(unitsPerPoint, 1)
            if plate.flags & 4 != 0 {
                box.add(turning: plate.center - reach, plate.center + reach, about: plate.anchor)
            } else {
                box.add(plate.center, reach: reach, from: 0, to: unitsPerPoint * 2)
            }
        }
    }

    init(_ glyphs: [GlyphInstance]) {
        self = glyphs.reduce(into: .empty) { $0.add(turning: $1.origin, $1.origin + $1.size, about: $1.anchor) }
    }

    init(_ wires: [WireRecord], unitsPerPoint: Float) {
        self = wires.reduce(into: .empty) { box, wire in
            box.add((wire.a + wire.b) / 2, reach: simd_abs(wire.b - wire.a) / 2 + wire.width * Swift.max(unitsPerPoint, 1) * 2, from: 0, to: Swift.max(wire.heightA, wire.heightB) + unitsPerPoint * 2)
        }
    }

    init(_ particles: [ParticleInstance], unitsPerPoint: Float) {
        self = particles.reduce(into: .empty) { box, particle in
            box.add(particle.position, reach: SIMD2(repeating: particle.size * 4 + unitsPerPoint * 8), from: 0, to: particle.height + particle.size * 4 + unitsPerPoint * 8)
        }
    }

    init(_ batch: StreamBatch, unitsPerPoint: Float) {
        let size = (batch.streams.map(\.size).max() ?? 0) * 4 + unitsPerPoint * 8
        let highest = batch.streams.map { Swift.max($0.startHeight, $0.endHeight) + $0.lift }.max() ?? 0
        self = batch.points.reduce(into: .empty) { $0.add(SIMD2($1.x, $1.y), reach: SIMD2(repeating: size), from: 0, to: highest + size) }
    }

    /// Whichever way a label from `low` to `high` on the page turns about its anchor, it's no further from it.
    private mutating func add(turning low: SIMD2<Float>, _ high: SIMD2<Float>, about anchor: SIMD2<Float>) {
        let reach = simd_length(simd_max(simd_abs(low - anchor), simd_abs(high - anchor)))
        add(anchor, reach: SIMD2(repeating: reach), from: -reach, to: reach)
    }

    private mutating func add(_ center: SIMD2<Float>, reach: SIMD2<Float>, from low: Float, to high: Float) {
        formUnion(BoundingBox(min: [center.x - reach.x, low, center.y - reach.y], max: [center.x + reach.x, high, center.y + reach.y]))
    }
}
