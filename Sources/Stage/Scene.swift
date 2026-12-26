import CoreGraphics
import Foundation
import simd

/// A colour as the renderer takes it: red, green, blue and alpha from 0 to 1, not premultiplied.
public typealias StageColor = SIMD4<Float>

extension StageColor {
    /// From a hex value such as `0x39D5FF`.
    public init(hex: UInt32, alpha: Float = 1) {
        self.init(Float((hex >> 16) & 0xFF) / 255, Float((hex >> 8) & 0xFF) / 255, Float(hex & 0xFF) / 255, alpha)
    }

    /// From OKLCH, where equal steps look equal: `lightness` and `chroma` as CSS gives them, and `hue` in degrees. A
    /// colour sRGB can't show is brought to the nearest edge of each channel.
    public init(lightness: Double, chroma: Double, hue: Double, alpha: Float = 1) {
        let radians = hue * .pi / 180
        let (a, b) = (chroma * cos(radians), chroma * sin(radians))
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        func channel(_ linear: Double) -> Float {
            let encoded = linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055
            return Float(Swift.min(Swift.max(encoded, 0), 1))
        }
        self.init(
            channel(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
            channel(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
            channel(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), alpha
        )
    }

    public func with(alpha: Float) -> StageColor { StageColor(x, y, z, alpha) }

    /// Mixed toward `other` by `amount`, from 0 (all this) to 1 (all other).
    public func mixed(with other: StageColor, by amount: Float) -> StageColor { self + (other - self) * amount }

    /// How bright it looks, from 0 to 1, as the web's contrast rules have it.
    public var luminance: Float { 0.2126 * Self.linear(x) + 0.7152 * Self.linear(y) + 0.0722 * Self.linear(z) }

    /// A channel in linear light, where brightness adds up, from sRGB.
    private static func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }

    /// Turned toward white, only as far as it takes to be `ratio` times as bright as `background`; as it is if it already is.
    public func lightened(toContrast ratio: Float, with background: StageColor) -> StageColor {
        let (own, needed) = (luminance, Swift.min(ratio * (background.luminance + 0.05) - 0.05, 1))
        guard own < needed else { return self }
        let share = (needed - own) / (1 - own)
        func channel(_ c: Float) -> Float {
            let linear = Self.linear(c), mixed = linear + (1 - linear) * share
            return mixed <= 0.0031308 ? 12.92 * mixed : 1.055 * pow(mixed, 1 / 2.4) - 0.055
        }
        return StageColor(channel(x), channel(y), channel(z), w)
    }
}

/// A tile's outline, from what its verb does (the theme notes in the design).
public enum TileShape: Int32, Sendable, CaseIterable, Codable {
    /// Rounded rectangle, the default.
    case rectangle = 0
    /// A true source, which makes messages itself.
    case circle = 1
    /// An inverted triangle: a filter, which lets some messages through.
    case filter = 2
    /// Pointing right: sends messages out of the pipeline.
    case send = 3
    /// Pointing left: receives messages from outside.
    case receive = 4
}

/// A module drawn as a tile: a shape with depth, a hatched shadow and an outline in its role's colour.
public struct StageTile: Sendable, Equatable {
    public var id: String
    public var shape: TileShape
    /// The tile's face, in world units; its depth hangs below this.
    public var frame: CGRect
    public var color: StageColor
    /// How far the red flash of a failure has faded, from 1 (just failed) to 0.
    public var flash: Float
    public var isHovered: Bool
    public var isSelected: Bool
    /// Greyed, as for a pipeline that has ended or a host that can't be reached.
    public var isDimmed: Bool
    /// Outlined with dashes and without depth: a module in the text that isn't running yet, or one being mended.
    public var isGhost: Bool
    /// Gated (`@permission`, or what its verb requires): a lock is drawn on its face.
    public var isGated: Bool
    /// Refusing messages at its gate now: its lock is drawn in the error colour.
    public var isDenying: Bool
    /// A copy that `Distribute` made of another module: drawn as its original is, with a dashed edge.
    public var isCopy: Bool
    /// How tall it stands where it's seen at a tilt, in world units: taller the more messages wait at it
    /// (``CityLook/height(queued:)``). The flat view draws every tile with the theme's depth.
    public var height: CGFloat
    /// How brightly the lines round it between storeys glow, from 0 to 1, for those it has just reached: the nth line's is at
    /// n % 4. Seen at a tilt only.
    public var storeyGlow = SIMD4<Float>()

    public init(
        id: String, shape: TileShape, frame: CGRect, color: StageColor, flash: Float = 0, isHovered: Bool = false,
        isSelected: Bool = false, isDimmed: Bool = false, isGhost: Bool = false, isGated: Bool = false, isDenying: Bool = false,
        isCopy: Bool = false, height: CGFloat = 0
    ) {
        self.height = height
        self.isCopy = isCopy
        self.isGated = isGated
        self.isDenying = isDenying
        self.id = id
        self.shape = shape
        self.frame = frame
        self.color = color
        self.flash = flash
        self.isHovered = isHovered
        self.isSelected = isSelected
        self.isDimmed = isDimmed
        self.isGhost = isGhost
    }
}

/// A wire between tiles, as a polyline with the length along it at each point, so particles can be placed on it.
public struct StageWire: Sendable, Equatable {
    public enum Kind: Int32, Sendable {
        case main = 0
        /// Carries only errors, to a module with `@errors`: dashed.
        case errors = 1
        /// Goes back against the flow, closing a cycle.
        case backward = 2
        /// A flow between pipelines that's only declared: dashed, with dashes that keep their length on screen.
        case declared = 3
        /// A flow between pipelines, or to the boundary, that's been seen.
        case flow = 4
    }

    public var id: String
    public var kind: Kind
    public var points: [CGPoint]
    /// The length from the start to each point.
    public var lengths: [CGFloat]
    public var color: StageColor
    public var isHovered: Bool
    /// Its width in pixels at 1×, when not the theme's for wires, such as a flow's, which grows with its rate.
    public var width: Float?
    /// What keeps it apart from the wires it crosses, if anything.
    public var casing: Casing?
    /// How high its middle rises where it's seen at a tilt, in world units: a flow between hosts arcs over the ground. The
    /// flat view draws it on the ground.
    public var lift: CGFloat = 0
    /// How high its ends are, seen so, such as for messages that fall from a tile's roof.
    public var startHeight: CGFloat = 0
    public var endHeight: CGFloat = 0

    /// An edge either side of a wire in the colour of what's behind it, so it reads as passing over what it crosses.
    public struct Casing: Sendable, Equatable {
        /// The edge's width on each side, in pixels at 1×.
        public var width: Float
        /// How far from the wire's ends it starts, in world units, so it doesn't cut the wires that share its end.
        public var inset: CGFloat
        public var color: StageColor
    }

    public var length: CGFloat { lengths.last ?? 0 }

    public init(id: String, kind: Kind, points: [CGPoint], color: StageColor, isHovered: Bool = false, width: Float? = nil) {
        self.id = id
        self.kind = kind
        self.points = points
        self.color = color
        self.isHovered = isHovered
        self.width = width
        var lengths: [CGFloat] = [0]
        for (a, b) in zip(points, points.dropFirst()) { lengths.append(lengths.last! + hypot(b.x - a.x, b.y - a.y)) }
        self.lengths = lengths
    }

    /// The point `distance` along the wire, and the direction it runs there.
    public func point(at distance: CGFloat) -> (point: CGPoint, direction: CGVector) {
        guard points.count > 1 else { return (points.first ?? .zero, CGVector(dx: 1, dy: 0)) }
        let along = min(max(distance, 0), length)
        var low = 0
        var high = lengths.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if lengths[middle] <= along { low = middle } else { high = middle }
        }
        let span = lengths[high] - lengths[low]
        let t = span > 0 ? (along - lengths[low]) / span : 0
        let a = points[low]
        let b = points[high]
        let direction = span > 0 ? CGVector(dx: (b.x - a.x) / span, dy: (b.y - a.y) / span) : CGVector(dx: 1, dy: 0)
        return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), direction)
    }

    /// How high the wire is `distance` along it.
    public func height(at distance: CGFloat) -> CGFloat {
        guard lift != 0 || startHeight != 0 || endHeight != 0, length > 0 else { return 0 }
        let t = min(max(distance / length, 0), 1)
        return startHeight + (endHeight - startHeight) * t + lift * 4 * t * (1 - t)
    }

    /// The distance from `point` to the nearest part of the wire, as it lies on the ground.
    public func distance(to point: CGPoint) -> CGFloat {
        var best = CGFloat.infinity
        for (a, b) in zip(points, points.dropFirst()) {
            let dx = b.x - a.x
            let dy = b.y - a.y
            let span = dx * dx + dy * dy
            let t = span > 0 ? min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / span, 0), 1) : 0
            best = min(best, hypot(point.x - (a.x + dx * t), point.y - (a.y + dy * t)))
        }
        return best
    }
}

/// How particles look. They change style where one stops being one message, so you can tell which you're seeing.
public enum ParticleStyle: Int32, Sendable {
    /// One particle is one message: a round dot with a halo.
    case message = 0
    /// Particles show a rate, not single messages: short streaks.
    case rate = 1
    /// Fading as it goes, for messages that end inside a module or spill off it.
    case fading = 2
    /// A real message, from a probe or sent in: a ring round a bright core, which opens the message when clicked.
    case tracer = 3
}

/// Evenly spaced particles moving along a path, drawn on the GPU from the path, a spacing and a running phase, so a
/// million messages a second cost the same to draw as one.
public struct ParticleStream: Sendable, Equatable {
    /// The path, as a wire.
    public var path: StageWire
    /// Distance between particles, in world units.
    public var spacing: CGFloat
    /// How far the first particle is along, from 0 up to ``spacing``.
    public var phase: CGFloat
    public var color: StageColor
    /// Its particles' radius, in world units.
    public var size: CGFloat
    public var style: ParticleStyle

    public init(path: StageWire, spacing: CGFloat, phase: CGFloat, color: StageColor, size: CGFloat, style: ParticleStyle) {
        self.path = path
        self.spacing = spacing
        self.phase = phase
        self.color = color
        self.size = size
        self.style = style
    }

    /// How many particles it has on its path.
    public var count: Int {
        guard spacing > 0, path.length > 0 else { return 0 }
        return Int(((path.length - phase) / spacing).rounded(.down)) + 1
    }
}

/// One particle placed on its own, such as a message on a slow wire or a queued one.
public struct StageParticle: Sendable, Equatable {
    public var position: CGPoint
    /// The way it's heading, for streaks.
    public var direction: CGVector
    public var color: StageColor
    public var size: CGFloat
    public var style: ParticleStyle
    /// How high it is, as when it's on a wire that rises.
    public var height: CGFloat
    /// What it belongs to: a wire's or flow's id, such as `m1>m2` or `m3.dropped`, or `m3.queued`.
    public var owner: String

    public init(
        position: CGPoint, direction: CGVector = CGVector(dx: 1, dy: 0), color: StageColor, size: CGFloat, style: ParticleStyle,
        height: CGFloat = 0, owner: String = ""
    ) {
        self.height = height
        self.position = position
        self.direction = direction
        self.color = color
        self.size = size
        self.style = style
        self.owner = owner
    }
}

/// A font for the stage's text, from the system's.
public struct StageFont: Sendable, Hashable, Codable {
    public enum Weight: String, Sendable, Hashable, Codable { case regular, medium, semibold }

    public var size: CGFloat
    public var weight: Weight
    /// Digits all one width, for numbers that change.
    public var monospacedDigits: Bool

    public init(size: CGFloat, weight: Weight = .regular, monospacedDigits: Bool = false) {
        self.size = size
        self.weight = weight
        self.monospacedDigits = monospacedDigits
    }

    /// Sized in world units to be as large on screen as its size in points, where a world unit takes `scale` of them.
    func drawn(at scale: CGFloat) -> StageFont {
        StageFont(size: size / scale, weight: weight, monospacedDigits: monospacedDigits)
    }
}

/// A line of text in world units, aligned left from its origin, which is on its baseline. Seen at a tilt, it turns about its
/// anchor to face the camera: what's right of the anchor on the page, or below it, is right of it or below it in the view.
public struct StageText: Sendable, Equatable {
    public var string: String
    public var origin: CGPoint
    public var font: StageFont
    public var color: StageColor
    /// The tile it labels, if any.
    public var tile: String?
    /// The point on the ground that it's a label of.
    public var anchor: CGPoint

    public init(_ string: String, at origin: CGPoint, of anchor: CGPoint? = nil, font: StageFont, color: StageColor, tile: String? = nil) {
        self.anchor = anchor ?? origin
        self.string = string
        self.origin = origin
        self.font = font
        self.color = color
        self.tile = tile
    }
}

/// A plate under what's drawn: a host or a pipeline as the Continuum shows them when zoomed out (design, section 2), a
/// rounded rectangle, or a circle when its corners are round enough, with an outline whose width is in points.
public struct StageRegion: Sendable, Equatable {
    public var id: String
    public var frame: CGRect
    /// In world units; half the shorter side makes a circle or a pill.
    public var cornerRadius: CGFloat
    public var fill: StageColor
    public var stroke: StageColor
    /// In points, the same at every zoom.
    public var strokeWidth: Float
    public var isDashed: Bool
    public var isHovered: Bool
    public var isSelected: Bool
    /// A glow round it, from 0 to 1, such as for a host that's busy.
    public var glow: Float
    /// The point on the ground it turns about to face the camera, as text does, if it's part of a label; nil for one that lies
    /// on the ground.
    public var anchor: CGPoint?

    public init(
        id: String, frame: CGRect, cornerRadius: CGFloat, fill: StageColor, stroke: StageColor, strokeWidth: Float = 1.5,
        isDashed: Bool = false, isHovered: Bool = false, isSelected: Bool = false, glow: Float = 0, anchor: CGPoint? = nil
    ) {
        self.anchor = anchor
        self.id = id
        self.frame = frame
        self.cornerRadius = cornerRadius
        self.fill = fill
        self.stroke = stroke
        self.strokeWidth = strokeWidth
        self.isDashed = isDashed
        self.isHovered = isHovered
        self.isSelected = isSelected
        self.glow = glow
    }
}

/// Everything to draw in one frame, independent of the renderer.
public struct StageSnapshot: Sendable {
    /// Plates of hosts and pipelines, drawn first.
    public var regions: [StageRegion] = []
    public var tiles: [StageTile] = []
    public var wires: [StageWire] = []
    /// Arrows and marks at the pipeline's edge, drawn over the wires: messages coming in to an inlet or going out of an
    /// outlet, and where text from outside comes in. They aren't links, so nothing finds them as wires.
    public var arrows: [StageWire] = []
    /// Streams along wires, drawn under the tiles.
    public var streams: [ParticleStream] = []
    /// Particles placed one by one, drawn under the tiles.
    public var particles: [StageParticle] = []
    /// Streams and particles drawn over the tiles, such as those ending inside one.
    public var overStreams: [ParticleStream] = []
    public var overParticles: [StageParticle] = []
    /// Plates behind labels, drawn over the tiles and under the text, so a label stays readable over what it covers.
    public var labelPlates: [StageRegion] = []
    public var texts: [StageText] = []
    public var camera = Camera()
    /// The look to draw everything with.
    public var theme = Theme.standard
    /// Seconds on the stage's clock, for anything the renderer animates itself.
    public var time: Double = 0
    /// How far the starfield has travelled, in star lifetimes; its fractional part is all that matters.
    public var starTravel: Double = 0
    /// How fast it's travelling now, in star lifetimes a second, for the streaks of near stars.
    public var starSpeed: Double = 0
    /// How much of the starfield shows, from 0 to 1, as it fades in or out when switched on or off.
    public var starOpacity: Float = 0

    public var background: StageColor { theme.canvas.background }

    public init() {}
}
