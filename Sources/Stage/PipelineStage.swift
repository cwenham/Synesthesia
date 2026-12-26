import ContinuumKit
import CoreGraphics
import FlowKit
import Foundation
import LayoutKit
import MeepClient
import Observation

/// Something on the stage under the pointer.
public enum StageHit: Hashable, Sendable {
    /// A module's tile, by its key.
    case tile(String)
    /// A link's wire, by its key.
    case wire(String)
}

/// Keys held with a click.
public struct StageModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = StageModifiers(rawValue: 1)
    public static let shift = StageModifiers(rawValue: 2)
}

/// An element for VoiceOver: what it is and where it's shown, in view points.
public struct StageAccessibilityItem: Sendable, Equatable {
    public var hit: StageHit
    public var label: String
    public var frame: CGRect
}

/// The pipeline as its text has it, while the text is open beside the canvas (design, section 5): the language
/// server's graph of the text being typed, with keys that agree with the running pipeline's.
public struct TextGraph: Equatable, Sendable {
    public var graph: PipelineGraph
    /// Whether it's built from the text as it is now. While the text doesn't load, it's the last graph that did.
    public var current: Bool
    /// The lines, from 1, that differ from the text the graph was built from while it isn't current: modules written
    /// there are being mended.
    public var changedLines: ClosedRange<Int>?
    /// The file being edited, so lines are matched in it rather than in an included file.
    public var file: String

    public init(graph: PipelineGraph, current: Bool = true, changedLines: ClosedRange<Int>? = nil, file: String) {
        self.graph = graph
        self.current = current
        self.changedLines = changedLines
        self.file = file
    }
}

/// A module as the stage shows it: from the running pipeline, or from its text while that's open, with the running
/// module's counts when there is one.
@MainActor
public struct StageModule {
    public let key: String
    public let label: String
    public let verb: String
    public let name: String?
    public let role: VerbRole?
    public let inflections: [String]
    /// Where it's written, and its parameters, once known.
    public let graph: GraphModule?
    /// The running module with this key, for its counts.
    public let live: MeepModule?
    /// In the text but not running yet, as a module typed and not yet saved.
    public let isNew: Bool
    /// Written in lines being mended, while the text doesn't load.
    public let isBeingEdited: Bool
    /// Added by a proposal waiting to be accepted.
    public var isProposed = false
    /// Changed by a proposal waiting to be accepted.
    public var isChanged = false
    /// Taken out by a proposal waiting to be accepted.
    public var isRemoved = false

    public var counts: ModuleStats { live?.counts ?? .zero }
    public func rate(_ kind: CountKind) -> Double { live?.rates[kind] ?? 0 }
}

/// A link as the stage shows it, with the running link's counts when there is one.
@MainActor
public struct StageLink {
    public let key: String
    public let from: String
    public let to: String
    public let input: Int
    public let port: LinkPort
    public let types: [String]
    public let live: MeepLink?
    /// In the text but not running yet.
    public let isNew: Bool
    /// Added by a proposal waiting to be accepted.
    public var isProposed = false
    /// Taken out by a proposal waiting to be accepted.
    public var isRemoved = false
}

/// Edits proposed but not yet accepted, as the graph they'd make (design, section 8): shown with new modules as
/// ghosts, and those they'd take out marked, until the person accepts or rejects them.
public struct ProposalGraph: Equatable, Sendable {
    public var graph: PipelineGraph
    /// The keys of the modules the edits add.
    public var added: Set<String>

    public init(graph: PipelineGraph, added: Set<String>) {
        self.graph = graph
        self.added = added
    }
}

/// What the canvas asks of the app: the platform's canvas sends it the gestures that change the pipeline, probe it,
/// or send messages into it.
@MainActor
public protocol StageEditing: AnyObject {
    /// Opens a probe on a module's output or a wire.
    func probe(_ target: Probe.Target)
    /// Opens the composer to send a message into a module.
    func compose(into key: String)
    /// Takes modules out; with `branch`, everything under them too.
    func delete(_ keys: Set<String>, branch: Bool)
    /// Moves a module, and everything under it, under another; with nil, it was dropped where it can't go.
    func move(_ key: String, under target: String?)
    /// Something dragged from elsewhere, such as a verb or a message, dropped on a tile, a wire or the background.
    /// Returns whether it was taken.
    func drop(_ payload: String, on hit: StageHit?) -> Bool
    /// The text's undo history, for ⌘Z on the canvas.
    var undoManager: UndoManager? { get }
}

/// A probe, or one of its messages, clicked on the canvas.
public struct OpenedMessage: Equatable, Sendable {
    /// A number that's new each time, so clicking the same one again opens it again.
    public let id: Int
    public let probe: UUID
    /// The message's id, or nil for the probe's mark.
    public let message: String?
}

/// Asks for the text beside the canvas, scrolled to a module.
public struct TextRequest: Equatable, Sendable {
    public let id: Int
    public let key: String?
}

/// One pipeline as a stage: its modules as tiles laid out left to right, its links as wires, and particles from its
/// live counts. A renderer asks it for a ``StageSnapshot`` each frame; a canvas sends it the pointer and gestures.
///
/// It reads the model each frame rather than being told of changes, so it's always drawing the latest counts.
/// Only what SwiftUI shows beside the canvas (what's hovered and selected) is observable.
@MainActor @Observable
public final class PipelineStage {
    public let pipeline: MeepPipeline
    public let host: MeepHost?

    /// What the pointer is over.
    public private(set) var hovered: StageHit?
    /// Where the pointer is, in view points.
    public private(set) var pointer: CGPoint = .zero
    /// The selected modules, by key.
    public private(set) var selection: Set<String> = []
    /// The text's graph, while the text is open beside the canvas; the stage draws it instead of the running graph.
    public private(set) var textGraph: TextGraph?
    /// A module pointed at in the text, lit as if hovered.
    public var pointedFromText: String?
    /// The latest ask to open the text beside the canvas: zooming in past the closest zoom over a tile, or
    /// double-clicking one.
    public private(set) var textRequest: TextRequest?
    /// The latest ask to show the C# of a module's inflection beside the canvas (design, section 2, level 1).
    public private(set) var codeRequest: TextRequest?
    /// Edits proposed and waiting, drawn over what's shown.
    public private(set) var proposal: ProposalGraph?
    /// What the drawing says about the pipeline's shape, such as why a module's Taps have gone brown, to show beside it.
    public private(set) var advice: [DesignAdvice] = []
    /// What a drag would drop onto now, lit as if hovered.
    @ObservationIgnored public var dropTarget: StageHit?
    /// The probes open on this pipeline, drawn as marks where they're on, with their messages as tracers.
    @ObservationIgnored public var probes: [Probe] = []
    /// Modules and wires, by key, lit as the path a message would take, before it's sent.
    @ObservationIgnored public var litPath: Set<String> = []
    /// A probe or one of its messages, clicked on the canvas, for the probe's panel to show.
    public private(set) var openedMessage: OpenedMessage?
    @ObservationIgnored private var injections: [(key: String, time: Double)] = []
    /// A tile being dragged, and where the pointer is, in view points.
    @ObservationIgnored private var draggedTile: (key: String, point: CGPoint)?
    @ObservationIgnored private var drawnTracers: [(opened: OpenedMessage, position: CGPoint)] = []
    @ObservationIgnored private var openings = 0
    /// Whoever makes the edits the canvas's gestures ask for.
    @ObservationIgnored public weak var editing: (any StageEditing)?

    /// What's shown now, from the running pipeline or the text's graph, rebuilt when either changes.
    @ObservationIgnored private let shownWatch = ChangeWatch()
    @ObservationIgnored private var shownModules: [StageModule] = []
    @ObservationIgnored private var shownLinks: [StageLink] = []
    @ObservationIgnored private var moduleIndex: [String: Int] = [:]
    @ObservationIgnored private var linkIndex: [String: Int] = [:]
    @ObservationIgnored private var textRequests = 0
    /// How far a pinch has gone past the closest zoom, toward opening the text.
    @ObservationIgnored private var pastClosest: CGFloat = 1

    @ObservationIgnored private var tiles: [String: PlacedTile] = [:]
    /// The arrows in to inlets and out of outlets, by module, and where the layout put those with a place of their own.
    @ObservationIgnored private var crossings: [String: PlacedCrossing] = [:]
    @ObservationIgnored private var crossingPlaces: [String: CGPoint] = [:]
    /// What the shown graph says of the pipeline's shape.
    @ObservationIgnored private var reading = PipelineReading()
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var bends: [String: [CGPoint]] = [:]
    @ObservationIgnored private var oldBends: [String: [CGPoint]] = [:]
    @ObservationIgnored private var backward: Set<String> = []
    @ObservationIgnored private var bounds: CGRect = .zero
    @ObservationIgnored private var signature = ""
    @ObservationIgnored private var moving: Easing<Double>?
    @ObservationIgnored private var wires: [String: StageWire] = [:]
    @ObservationIgnored private var wiresNeedRouting = true

    @ObservationIgnored private var camera = Camera()
    @ObservationIgnored private var cameraEasing: Easing<Camera>?
    /// Where the Continuum has put the pipeline (design, section 2): its layout's top left, in the world every host
    /// and pipeline shares. Moving it eases the tiles there.
    @ObservationIgnored public private(set) var origin: CGPoint = .zero
    /// Whether the next layout puts tiles in place at once rather than easing them there.
    @ObservationIgnored private var placesAtOnce = false

    /// Puts the pipeline's layout at `origin` in the shared world: eased there, as when the Continuum is packed again,
    /// or at once, the first time it's placed.
    public func place(at origin: CGPoint, animated: Bool) {
        guard origin != self.origin else { return }
        self.origin = origin
        if !animated { placesAtOnce = true }
    }
    /// While the stage is drawn as part of the Continuum, the camera the Continuum is seen with; the stage then
    /// doesn't move a camera of its own.
    @ObservationIgnored public private(set) var sharedCamera: Camera?
    /// Asked to move the camera while the Continuum draws the stage: to show a module, fit the pipeline or zoom a step.
    @ObservationIgnored public var cameraMover: ((Camera) -> Void)?
    /// How far the layout was shifted to put it at ``origin``.
    @ObservationIgnored private var shift: CGVector = .zero
    /// Whether the person has moved the camera; until they do, it follows the layout.
    @ObservationIgnored private var cameraMoved = false
    @ObservationIgnored private var fitted = false
    @ObservationIgnored private var viewSize: CGSize = .zero
    @ObservationIgnored private var time: Double = 0

    /// The look it draws with: ``Theme/current``, taken at the start of each frame.
    @ObservationIgnored public private(set) var theme = Theme.current
    /// The starfield's speed now, eased toward the theme's; how far it has travelled; and how much of it shows.
    @ObservationIgnored private var starSpeed: Double = 0
    @ObservationIgnored private var starTravel: Double = 0
    @ObservationIgnored private var starOpacity: Float = 0

    @ObservationIgnored private var wireFlows: [String: WireFlows] = [:]
    @ObservationIgnored private var tileFlows: [String: TileFlows] = [:]

    private struct PlacedTile {
        var shape: TileShape
        var size: CGSize
        /// The node's frame from the layout: the tile at its top left, its label below.
        var frame: CGRect
        /// How wide its label is, which is less than its frame when an arrow out of it is beside it.
        var labelWidth: CGFloat
        var from: CGRect?
        var color: StageColor
        var title: String
        var detail: String
    }

    private struct WireFlows {
        var messages = Flow()
        var errors = Flow()
    }

    private struct TileFlows {
        var heldBack = Flow()
        var dropped = Flow()
        var expired = Flow()
        var failures: Int64?
        var flashed: Double = -10
        /// How tall it stands, as its queue grows and shrinks.
        var height = EasedLength()
        var storeys = Storeys()
    }

    public init(pipeline: MeepPipeline, host: MeepHost?) {
        self.pipeline = pipeline
        self.host = host
    }

    /// Whether the counts are live: the host can be reached and the pipeline is running.
    public var isCurrent: Bool {
        (host?.isReachable ?? true) && pipeline.state.isLive
    }

    // MARK: Each frame

    /// Everything to draw at `time`, in seconds on a steady clock, in a view of `size` points.
    public func frame(at time: Double, viewSize size: CGSize) -> StageSnapshot {
        let elapsed = self.time == 0 ? 0 : min(max(time - self.time, 0), 0.1)
        self.time = time
        adopt(Theme.current)
        advanceStars(by: elapsed)
        if let sharedCamera {
            viewSize = size
            camera = sharedCamera
            cameraEasing = nil
            layOutIfChanged()
        } else {
            if size != viewSize {
                viewSize = size
                if !cameraMoved, fitted { camera = destination.fitting(bounds, in: size) }
            }
            layOutIfChanged()
            if !fitted, !tiles.isEmpty, size.width > 0 {
                camera = destination.fitting(bounds, in: size)
                fitted = true
            }
            if let easing = cameraEasing {
                camera = easing.value(at: time)
                if easing.isDone(at: time) { cameraEasing = nil }
            }
        }

        var snapshot = StageSnapshot()
        var labels: [TileLabel] = []
        snapshot.camera = camera
        snapshot.time = time
        snapshot.theme = theme
        snapshot.starTravel = starTravel
        snapshot.starOpacity = starOpacity
        snapshot.starSpeed = starSpeed
        let current = isCurrent
        let progress = moving.map { CGFloat($0.progress(at: time)) } ?? 1
        if let moving, moving.isDone(at: time) {
            self.moving = nil
            for key in tiles.keys { tiles[key]?.from = nil }
            oldBends = [:]
            wiresNeedRouting = true
        }
        if moving != nil { wiresNeedRouting = true }

        // Tiles.
        var faces: [String: CGRect] = [:]
        for key in order {
            guard let tile = tiles[key] else { continue }
            let node = tile.from.map { mix($0, tile.frame, progress) } ?? tile.frame
            let face = CGRect(origin: node.origin, size: tile.size)
            faces[key] = face
        }

        // Wires, routed again only when tiles have moved.
        if wiresNeedRouting {
            route(faces: faces, progress: progress)
            wiresNeedRouting = moving != nil
        }
        // Taps' lines last, so their casings pass over the rest.
        var tapLines: [StageWire] = []
        for link in shownLinks {
            guard var wire = wires[link.key] else { continue }
            let isTap = reading.taps(ofLink: link.key) != nil
            wire.isHovered = hovered == .wire(link.key) || dropTarget == .wire(link.key) || litPath.contains(link.key)
            if link.isProposed {
                wire.color = theme.colors.proposed.with(alpha: 0.6)
            } else if link.isRemoved {
                wire.color = theme.colors.error.with(alpha: 0.45)
            } else if !current || link.isNew {
                // A Tap's keeps some of its colour, since a tangle shows while the text is being written too.
                let dimmed = isTap ? theme.colors.dimmed.mixed(with: wire.color, by: 0.55) : theme.colors.dimmed
                wire.color = dimmed.with(alpha: link.isNew ? 0.45 : 0.6)
            }
            if isTap { tapLines.append(wire) } else { snapshot.wires.append(wire) }
        }
        snapshot.wires += tapLines

        // Particles along the wires.
        for link in shownLinks {
            guard let wire = wires[link.key] else { continue }
            var flows = wireFlows[link.key] ?? WireFlows()
            let counts = counts(of: link)
            // A busy line is covered by its particles, so a Tap's are its line's colour, or its tangle wouldn't show.
            let color = reading.taps(ofLink: link.key).map { taps in
                theme.taps.color(place: taps.place, tangle: taps.tangle)
                    .mixed(with: theme.colors.highlight, by: theme.particles.lighten * Float(1 - taps.tangle))
            } ?? particleColor(from: link.from)
            if current {
                flows.messages.observe(counts.messages, rate: counts.messageRate, at: time)
                flows.errors.observe(counts.errors, rate: counts.errorRate, at: time)
            } else {
                flows.messages.stop()
                flows.errors.stop()
            }
            flows.messages.advance(to: time, by: elapsed, rate: counts.messageRate, length: wire.length)
            flows.errors.advance(to: time, by: elapsed, rate: counts.errorRate, length: wire.length)
            add(flows.messages.draw(on: wire, rate: counts.messageRate, at: time, color: color, sizes: theme.particles), to: &snapshot, over: false)
            add(flows.errors.draw(on: wire, rate: counts.errorRate, at: time, color: theme.colors.error, sizes: theme.particles), to: &snapshot, over: false)
            wireFlows[link.key] = flows
        }

        drawProbes(into: &snapshot, faces: faces)

        // Tiles, with what ends inside them, spills off them, and waits at them.
        for key in order {
            guard let tile = tiles[key], let face = faces[key], let module = shownModule(key) else { continue }
            var flows = tileFlows[key] ?? TileFlows()
            let failures = module.counts.failed + module.counts.refused
            if current, let before = flows.failures, failures > before { flows.flashed = time }
            flows.failures = failures
            let flash = Float(max(0, 1 - (time - flows.flashed) / theme.tiles.flashSeconds))

            let ghost = module.isNew || module.isBeingEdited || module.isProposed || module.isRemoved
            flows.height.ease(to: ghost ? 0 : theme.city.height(queued: module.counts.queued), at: time, over: theme.city.heightSeconds)
            // Seen at a tilt, what a tile holds back is on its roof, what it drops falls from there, and what expires goes up
            // like smoke.
            let height = flows.height.value(at: time)
            flows.storeys.follow(height, look: theme.city, at: time)
            let roof = height + theme.particles.messageSize

            let center = CGPoint(x: face.midX, y: face.midY)
            let inlet = CGPoint(x: center.x + tile.shape.leftEdge(atY: 0, size: tile.size) + 2, y: center.y)
            if module.role == .filter {
                var path = StageWire(id: "\(key).held", kind: .main, points: [inlet, CGPoint(x: center.x, y: center.y - 4)], color: .zero)
                (path.startHeight, path.endHeight) = (roof, roof)
                drawTileFlow(&flows.heldBack, count: module.counts.heldBack, rate: module.rate(.heldBack), path: path,
                             color: tile.color, current: current, elapsed: elapsed, into: &snapshot)
            }
            let bottom = CGPoint(x: center.x + 6, y: face.maxY + theme.tiles.depth - 2)
            var spill = StageWire(id: "\(key).dropped", kind: .main, points: WireRouter.route(
                from: bottom, to: CGPoint(x: bottom.x + 26, y: bottom.y + 34), through: []), color: .zero)
            spill.startHeight = height
            drawTileFlow(&flows.dropped, count: module.counts.dropped, rate: module.rate(.dropped), path: spill,
                         color: theme.colors.dropped, current: current, elapsed: elapsed, into: &snapshot)
            let top = CGPoint(x: center.x - 8, y: face.minY + 4)
            var rise = StageWire(id: "\(key).expired", kind: .main, points: [top, CGPoint(x: top.x - 6, y: top.y - 30)], color: .zero)
            (rise.startHeight, rise.endHeight) = (roof, roof + theme.city.smokeRise)
            drawTileFlow(&flows.expired, count: module.counts.expired, rate: module.rate(.expired), path: rise,
                         color: theme.colors.expired, current: current, elapsed: elapsed, into: &snapshot)
            tileFlows[key] = flows

            if module.counts.queued > 0 {
                pile(module.counts.queued, at: inlet, color: tile.color.with(alpha: current ? 0.9 : 0.4), owner: "\(key).queued", into: &snapshot)
            }

            let color = module.isRemoved ? theme.colors.error : module.isProposed ? theme.colors.proposed : module.isBeingEdited ? theme.colors.editing
                : current ? tile.color : theme.colors.dimmed.mixed(with: tile.color, by: 0.25)
            var drawn = StageTile(
                id: key, shape: tile.shape, frame: face, color: color, flash: current ? flash : 0,
                isHovered: hovered == .tile(key) || pointedFromText == key || dropTarget == .tile(key) || litPath.contains(key),
                isSelected: selection.contains(key),
                isDimmed: (!current || module.isNew) && !module.isProposed && !module.isRemoved, isGhost: ghost,
                isGated: module.graph?.isGated ?? false, isDenying: current && module.rate(.denied) > 0,
                isCopy: module.graph?.copyOf != nil, height: height
            )
            drawn.storeyGlow = flows.storeys.glow(at: time, look: theme.city)
            snapshot.tiles.append(drawn)
            drawEdge(of: module, tile: tile, face: face, isLit: current && !module.isNew, into: &snapshot)
            labels.append(label(of: module, tile: tile, face: face, current: current))
        }
        if camera.isFlat {
            snapshot.texts += labels.flatMap(\.lines)
        } else {
            var tilted = TiltedLabels(among: snapshot.tiles, seenBy: Sight(camera, in: viewSize), shaper: .shared)
            snapshot.texts += tilted.fit(labels)
        }
        drawDraggedTile(into: &snapshot)
        return snapshot
    }

    // MARK: In the Continuum

    /// Draws with the Continuum's camera from now on, in a view of `size` points, rather than a camera of its own.
    public func share(_ camera: Camera, viewSize size: CGSize) {
        sharedCamera = camera
        self.camera = camera
        viewSize = size
        cameraEasing = nil
        cameraMoved = true
        fitted = true
    }

    /// Lays the pipeline out, if it has changed, without drawing it, so the Continuum knows its size. Returns whether that changed.
    func prepare(at time: Double) -> Bool {
        if self.time == 0 { self.time = time }
        adopt(Theme.current)
        let size = bounds.size
        layOutIfChanged()
        return bounds.size != size
    }

    /// The pipeline's tiles and labels, in world units: where its layout is, from ``origin``.
    public var layoutBounds: CGRect { bounds }

    /// A tile's frame as laid out, eased or not.
    func tileFrame(_ key: String) -> CGRect? { tiles[key].map { CGRect(origin: $0.frame.origin, size: $0.size) } }

    /// The tiles' frames as laid out, eased or not, for drawing a pipeline small.
    public var tileFrames: [(key: String, frame: CGRect, shape: TileShape, color: StageColor)] {
        order.compactMap { key in
            guard let tile = tiles[key] else { return nil }
            return (key, CGRect(origin: tile.frame.origin, size: tile.size), tile.shape, tile.color)
        }
    }

    /// Eases the camera to `target`: its own, or the Continuum's while it draws the stage.
    private func move(to target: Camera) {
        if let cameraMover {
            cameraMover(target)
        } else {
            cameraEasing = Easing(from: camera, to: target, start: time)
        }
    }

    // MARK: Theme

    /// Draws with `new` from now on, laying the pipeline out again if its tiles or labels change size or shape.
    private func adopt(_ new: Theme) {
        guard new != theme else { return }
        let relayout = new.layoutMetrics != theme.layoutMetrics || new.roles != theme.roles || new.taps != theme.taps
        theme = new
        if relayout { signature = "" }
        wiresNeedRouting = true
    }

    /// Moves the starfield on by `elapsed` seconds. Changes of speed ease in over about a second, and switching it on
    /// or off fades it, so neither jumps.
    private func advanceStars(by elapsed: Double) {
        let field = theme.starfield
        starSpeed += (field.speed - starSpeed) * (1 - exp(-elapsed * 3))
        // Kept small, so the renderer's single-precision copy stays exact; the shader repeats every 100.
        starTravel = (starTravel + starSpeed * elapsed).truncatingRemainder(dividingBy: 100)
        starOpacity += ((field.isOn ? 1 : 0) - starOpacity) * Float(1 - exp(-elapsed * 4))
        if !field.isOn, starOpacity < 0.002 { starOpacity = 0 }
    }

    // MARK: Layout

    /// Lays the pipeline out again when its modules or links change, or moves it when the Continuum has, easing tiles from
    /// where they were.
    private func layOutIfChanged() {
        if shownWatch.isStale || signature.isEmpty {
            if shownWatch.isStale { shownWatch.read { rebuildShown() } }
            layOutIfDifferent()
        }
        if shift != CGVector(dx: origin.x, dy: origin.y) { moveToOrigin() }
        placesAtOnce = false
    }

    /// Moves the layout as it is to where the Continuum puts it now.
    private func moveToOrigin() {
        let by = CGVector(dx: origin.x - shift.dx, dy: origin.y - shift.dy)
        let eases = beginMove()
        for key in tiles.keys {
            tiles[key]!.from = eases ? drawnFrame(of: key) : nil
            tiles[key]!.frame = tiles[key]!.frame.offsetBy(dx: by.dx, dy: by.dy)
        }
        bends = bends.mapValues { $0.map { CGPoint(x: $0.x + by.dx, y: $0.y + by.dy) } }
        bounds = bounds.offsetBy(dx: by.dx, dy: by.dy)
        shift = CGVector(dx: origin.x, dy: origin.y)
        endMove(easing: eases)
    }

    /// Before its tiles are given new places: whether they ease there, rather than being put there.
    private func beginMove() -> Bool {
        let eases = !tiles.isEmpty && !placesAtOnce
        placesAtOnce = false
        oldBends = eases ? bends : [:]
        return eases
    }

    /// Once they have them.
    private func endMove(easing eases: Bool) {
        wiresNeedRouting = true
        guard eases else { return }
        moving = Easing(from: 0, to: 1, start: time, duration: 0.8)
        if !cameraMoved, viewSize.width > 0 {
            cameraEasing = Easing(from: camera, to: destination.fitting(bounds, in: viewSize), start: time)
        }
    }

    /// Where a tile's drawn now, on its way to its place or there.
    private func drawnFrame(of key: String) -> CGRect? {
        tiles[key].map { tile in tile.from.map { mix($0, tile.frame, CGFloat(moving?.progress(at: time) ?? 1)) } ?? tile.frame }
    }

    private func layOutIfDifferent() {
        let keys = shownModules.map(\.key)
        let signature = keys.joined(separator: ",") + "|" + shownLinks.map { $0.port == .errors ? "\($0.key)!" : $0.key }.joined(separator: ",")
            + "|" + shownModules.map { "\($0.role?.rawValue ?? "")\($0.label)\(detailText(for: $0))\(reading.crossings[$0.key]?.types ?? "")" }.joined(separator: ",")
        guard signature != self.signature else { return }
        self.signature = signature
        let shaper = TextShaper.shared
        var nodes: [LayoutGraph.Node] = []
        var edges: [LayoutGraph.Edge] = []
        // Arrows out come after what's written under their outlets, so the first child is the one that's level.
        var outward: [LayoutGraph.Node] = []
        var made: [String: PlacedTile] = [:]
        var edgeLabels: [String: (text: String, width: CGFloat, isInward: Bool, isBeside: Bool)] = [:]
        for module in shownModules {
            let shape = theme.roles[module.role].shape
            let size = theme.tiles.size(for: shape)
            let title = shaper.truncated(module.label, font: theme.labels.titleFont, width: theme.labels.maxWidth)
            let detail = shaper.truncated(detailText(for: module), font: theme.labels.detailFont, width: theme.labels.maxWidth)
            let labelWidth = max(shaper.width(of: title, font: theme.labels.titleFont), shaper.width(of: detail, font: theme.labels.detailFont), theme.labels.minWidth)
            var nodeSize = CGSize(width: max(size.width, labelWidth), height: theme.tiles.height + theme.tiles.depth + theme.labels.height)
            let width = nodeSize.width
            if let crossing = reading.crossings[module.key] {
                let text = shaper.truncated(crossing.types, font: theme.labels.detailFont, width: theme.labels.maxWidth)
                let textWidth = shaper.width(of: text, font: theme.labels.detailFont)
                // An outlet with nothing under it has room beside it for its arrow and label; the rest get a place.
                let isBeside = !crossing.isInward && !reading.feeding.contains(module.key)
                edgeLabels[module.key] = (text, textWidth, crossing.isInward, isBeside)
                if isBeside {
                    nodeSize.width = max(width, size.width + theme.edges.arrowLength + theme.edges.labelGap + textWidth)
                } else {
                    let node = LayoutGraph.Node(id: PlacedCrossing.node(for: module.key), size: CGSize(width: textWidth, height: nodeSize.height))
                    edges.append(LayoutGraph.Edge(id: node.id, from: crossing.isInward ? node.id : module.key, to: crossing.isInward ? module.key : node.id))
                    if crossing.isInward { nodes.append(node) } else { outward.append(node) }
                }
            }
            nodes.append(LayoutGraph.Node(id: module.key, size: nodeSize))
            made[module.key] = PlacedTile(
                shape: shape, size: size, frame: CGRect(origin: .zero, size: nodeSize), labelWidth: width, from: nil,
                color: color(for: module), title: title, detail: detail
            )
        }
        nodes += outward
        edges += shownLinks.map { link in
            // A Tap listens to a module from a tree of its own, unless it's written under it.
            let tap = moduleIndex[link.to].map { shownModules[$0] }.flatMap { $0.role == .tap ? $0 : nil }
            return LayoutGraph.Edge(id: link.key, from: link.from, to: link.to, input: link.input, startsTree: tap != nil && tap?.graph?.under != link.from)
        }
        var layout = LayeredLayout()
        layout.arrangement = theme.arrangement
        layout.columnAlignment = .leading
        layout.inputSpan = theme.tiles.inputSpan
        // Earlier places as hints, by the middle of each tile.
        let previous = tiles.mapValues { CGPoint(x: $0.frame.midX - shift.dx, y: $0.frame.midY - shift.dy) }
            .merging(crossingPlaces) { tile, _ in tile }
        let result = layout.layout(LayoutGraph(nodes: nodes, edges: edges), previous: previous)
        // Placed where the Continuum puts it.
        shift = CGVector(dx: origin.x, dy: origin.y)
        let shifted = { (point: CGPoint) in CGPoint(x: point.x + self.shift.dx, y: point.y + self.shift.dy) }

        let eases = beginMove()
        for (key, laid) in result.frames {
            let frame = laid.offsetBy(dx: shift.dx, dy: shift.dy)
            made[key]?.frame = frame
            if eases { made[key]?.from = drawnFrame(of: key) }
        }
        tiles = made
        crossingPlaces = [:]
        crossings = [:]
        for (key, label) in edgeLabels {
            let node = PlacedCrossing.node(for: key)
            if let place = result.frames[node] { crossingPlaces[node] = CGPoint(x: place.midX, y: place.midY) }
            crossings[key] = placedCrossing(label.text, width: label.width, isInward: label.isInward, of: key, in: result)
        }
        order = shownModules.map(\.key)
        bends = Dictionary(shownLinks.map { ($0.key, levelBends(of: $0, in: result).map(shifted)) }, uniquingKeysWith: { first, _ in first })
        backward = result.backward
        bounds = result.bounds.offsetBy(dx: shift.dx, dy: shift.dy)
        let advice = reading.groups.compactMap { self.advice(on: $0) }
        if advice != self.advice { self.advice = advice }
        wireFlows = wireFlows.filter { key, _ in linkIndex[key] != nil }
        tileFlows = tileFlows.filter { key, _ in made[key] != nil }
        endMove(easing: eases)
    }

    /// Where a wire bends: level past the tiles of each column it crosses, with its turns in the gaps between columns, so
    /// it never runs through a tile or its label. A Tap's line clears its own column too before it turns.
    private func levelBends(of link: StageLink, in layout: Layout) -> [CGPoint] {
        let bends = layout.bends[link.key] ?? []
        guard let column = layout.columns[link.from], let frame = layout.frames[link.from], !layout.backward.contains(link.key) else { return bends }
        var level = bends.enumerated().flatMap { index, bend in
            let span = layout.columnSpans[column + 1 + index]
            return [CGPoint(x: span.lowerBound, y: bend.y), CGPoint(x: span.upperBound, y: bend.y)]
        }
        if reading.taps(ofLink: link.key) != nil { level.insert(CGPoint(x: layout.columnSpans[column].upperBound, y: frame.midY), at: 0) }
        return level
    }

    /// The arrow at a tile's edge: beside the tile, or for one the layout gave a place out of line with it, running there.
    private func placedCrossing(_ text: String, width: CGFloat, isInward: Bool, of key: String, in layout: Layout) -> PlacedCrossing {
        let beside = PlacedCrossing(text, width: width, isInward: isInward, look: theme.edges)
        guard let place = layout.frames[PlacedCrossing.node(for: key)], let node = layout.frames[key], let column = layout.columns[key],
              let tile = tiles[key] else { return beside }
        let drop = place.midY - node.midY
        // The wires to what's under an outlet leave where its arrow does, so only an inlet's can be beside it.
        if isInward, abs(drop) < 1 { return beside }
        let edge = beside.edge(of: CGRect(origin: node.origin, size: tile.size), shape: tile.shape)
        return PlacedCrossing(
            text, width: width, isInward: isInward, look: theme.edges,
            to: CGPoint(x: (isInward ? place.maxX : place.minX) - edge.x, y: drop), bend: layout.columnSpans[column].upperBound - edge.x
        )
    }

    /// Its role's colour, or for a Tap, its line's, so it reads as belonging to the module it taps.
    private func color(for module: StageModule) -> StageColor {
        reading.taps(with: module.key).map { theme.taps.color(place: $0.place, tangle: $0.tangle) } ?? theme.roles[module.role].color
    }

    private func detailText(for module: StageModule) -> String {
        let graphModule = module.graph
        // Its parameters as they're written, with Meep2's own short form of what the first means, where it has one.
        let parameters = (graphModule?.parameters ?? []).map { $0.name == nil ? graphModule?.summary ?? $0.text : $0.written }
        // A gate's permissions follow, so `@permission` needn't be shown as well.
        let modifiers = graphModule?.modifiers.filter { $0.name != "permission" }.map { "@\($0.name)" } ?? []
        var parts: [String] = []
        // An unnamed module's title is its verb and number already, but not which inflection it is.
        let inflection = module.inflections.count == 1 && module.inflections[0] != module.verb ? ".\(module.inflections[0])" : ""
        if module.name != nil || !inflection.isEmpty { parts.append(module.verb + inflection) }
        parts += parameters.isEmpty ? [graphModule?.summary].compactMap(\.self) : parameters
        parts += modifiers
        // The tile's lock says it's gated; the line says by what.
        if let needs = graphModule?.permissions, !needs.isEmpty { parts.append(needs.joined(separator: " ")) }
        return parts.joined(separator: " ")
    }

    /// Routes each wire from its source's right edge to its input on the target's left edge, through its bends.
    private func route(faces: [String: CGRect], progress: CGFloat) {
        var routed: [String: StageWire] = [:]
        for link in shownLinks {
            guard let fromFace = faces[link.from], let toFace = faces[link.to],
                  let fromTile = tiles[link.from], let toTile = tiles[link.to] else { continue }
            let inputs = shownLinks.filter { $0.to == link.to }.map(\.input).max() ?? 1
            let offset = LayeredLayout.inputOffset(input: link.input, of: inputs, span: theme.tiles.inputSpan, spacing: theme.tiles.inputSpacing)
            // Ends just inside the shapes, under the tiles, so no gap shows.
            let start = CGPoint(x: fromFace.midX + fromTile.shape.rightEdge(atY: 0, size: fromTile.size) - 3, y: fromFace.midY)
            let end = CGPoint(x: toFace.midX + toTile.shape.leftEdge(atY: offset, size: toTile.size) + 3, y: toFace.midY + offset)
            var through = bends[link.key] ?? []
            // Bends from the layout are where the tiles' nodes' middles go; tiles sit at their top, so shift them up.
            let shift = (theme.tiles.height + theme.tiles.depth + theme.labels.height) / 2 - theme.tiles.height / 2
            through = through.map { CGPoint(x: $0.x, y: $0.y - shift) }
            if progress < 1, let old = oldBends[link.key], old.count == through.count {
                through = zip(old, through).map { o, n in
                    let o = CGPoint(x: o.x, y: o.y - shift)
                    return CGPoint(x: o.x + (n.x - o.x) * progress, y: o.y + (n.y - o.y) * progress)
                }
            }
            let kind: StageWire.Kind = backward.contains(link.key) ? .backward : (link.port == .errors ? .errors : .main)
            var wire = StageWire(
                id: link.key, kind: kind, points: WireRouter.route(from: start, to: end, through: through),
                color: kind == .errors ? theme.wires.errorColor : theme.wires.color
            )
            if let taps = reading.taps(ofLink: link.key) {
                wire.color = theme.taps.color(place: taps.place, tangle: taps.tangle)
                wire.width = theme.taps.width
                // What's behind it: the canvas, or in the Continuum the pipeline's plate.
                let behind = sharedCamera == nil ? theme.canvas.background
                    : theme.canvas.background.mixed(with: theme.continuum.districtFill, by: theme.continuum.districtFill.w).with(alpha: 1)
                wire.casing = StageWire.Casing(width: theme.taps.casing, inset: theme.taps.casingInset, color: behind)
            }
            routed[link.key] = wire
        }
        wires = routed
    }

    // MARK: The pipeline's edge, and its shape

    /// What crosses the pipeline's edge at a module: an arrow in to an inlet or out of an outlet, with the types it
    /// carries, and a funnel where the text it brings in from outside goes on.
    private func drawEdge(of module: StageModule, tile: PlacedTile, face: CGRect, isLit: Bool, into snapshot: inout StageSnapshot) {
        let tint: StageColor = module.isRemoved ? theme.colors.error.with(alpha: 0.45) : isLit || module.isProposed ? theme.wires.color.mixed(with: tile.color, by: theme.edges.arrowTint)
            : theme.colors.dimmed.with(alpha: 0.6)
        let isReadable = scale(at: CGPoint(x: face.midX, y: face.midY)) * theme.labels.detailFont.size >= theme.labels.smallestDetail
        if let crossing = crossings[module.key] {
            let edge = crossing.edge(of: face, shape: tile.shape)
            snapshot.arrows.append(crossing.arrow(id: "\(module.key).\(crossing.isInward ? "in" : "out")", from: edge, color: tint))
            if isReadable {
                let place = crossing.labelPlace(from: edge, heading: camera.heading)
                snapshot.texts.append(StageText(crossing.label, at: place.origin, of: place.anchor, font: theme.labels.detailFont, color: theme.colors.detail, tile: module.key))
            }
        }
        if isReadable, module.graph?.trust != nil, reading.feeding.contains(module.key) {
            let edge = CGPoint(x: face.midX + tile.shape.rightEdge(atY: 0, size: tile.size), y: face.midY)
            snapshot.arrows.append(theme.edges.funnel(id: "\(module.key).outside", at: edge, color: tint.mixed(with: theme.colors.highlight, by: isLit ? 0.3 : 0)))
        }
    }

    /// What crosses the pipeline's edge at a module, with every type: nil for one that's neither an inlet nor an outlet.
    public func crossing(of key: String) -> EdgeCrossing? {
        if shownWatch.isStale { rebuildShown() }
        return reading.crossings[key]
    }

    /// The Taps a hovered tile or wire is one of, and what there is to say about them.
    public func taps(at hit: StageHit) -> TapGroup? {
        if shownWatch.isStale { rebuildShown() }
        switch hit {
        case .tile(let key): return reading.taps(with: key)
        case .wire(let key): return reading.taps(ofLink: key)
        }
    }

    /// What to say about a group of Taps that has become a tangle.
    public func advice(on taps: TapGroup) -> DesignAdvice? {
        guard let text = taps.advice(for: shownModule(taps.tapped)?.label ?? taps.tapped) else { return nil }
        return DesignAdvice(
            id: "\(taps.tapped).\(taps.takesErrors ? "errors" : "messages")", module: taps.tapped, text: text,
            color: theme.taps.color(place: taps.place, tangle: taps.tangle)
        )
    }

    // MARK: Particles

    private struct LinkCounts {
        var messages: Int64
        var errors: Int64
        var messageRate: Double
        var errorRate: Double
    }

    /// What a link carried: its own counts, or for a daemon too old to count links, what its module received.
    private func counts(of link: StageLink) -> LinkCounts {
        if let live = link.live, live.isCounted {
            return LinkCounts(
                messages: live.carried - live.errors, errors: live.errors,
                messageRate: max(live.rate - live.errorRate, 0), errorRate: live.errorRate
            )
        }
        let single = shownLinks.filter { $0.to == link.to }.count == 1
        guard single, !link.isNew, link.port == .main, let target = shownModule(link.to)?.live else {
            return LinkCounts(messages: 0, errors: 0, messageRate: 0, errorRate: 0)
        }
        return LinkCounts(messages: target.counts.received, errors: 0, messageRate: target.rates[.received], errorRate: 0)
    }

    private func particleColor(from key: String) -> StageColor {
        let base = tiles[key]?.color ?? theme.colors.title
        return base.mixed(with: theme.colors.highlight, by: theme.particles.lighten)
    }

    private func drawTileFlow(
        _ flow: inout Flow, count: Int64, rate: Double, path: StageWire, color: StageColor, current: Bool,
        elapsed: Double, into snapshot: inout StageSnapshot
    ) {
        if current { flow.observe(count, rate: rate, at: time) } else { flow.stop() }
        flow.advance(to: time, by: elapsed, rate: rate, length: path.length)
        add(flow.draw(on: path, rate: rate, at: time, color: color, sizes: theme.particles, fading: true), to: &snapshot, over: true)
    }

    private func add(_ drawn: (stream: ParticleStream?, particles: [StageParticle]), to snapshot: inout StageSnapshot, over: Bool) {
        if over {
            if let stream = drawn.stream { snapshot.overStreams.append(stream) }
            snapshot.overParticles += drawn.particles
        } else {
            if let stream = drawn.stream { snapshot.streams.append(stream) }
            snapshot.particles += drawn.particles
        }
    }

    /// Messages waiting at a module, heaped on the wire at its input: one dot each up to 8, then more slowly.
    private func pile(_ queued: Int64, at inlet: CGPoint, color: StageColor, owner: String, into snapshot: inout StageSnapshot) {
        let dots = Self.pileSize(for: queued)
        let perRow = 5
        for index in 0..<dots {
            let row = index / perRow
            let column = index % perRow
            let x = inlet.x - 9 - CGFloat(column) * 5.4 - CGFloat(row) * 2.7
            let y = inlet.y - CGFloat(row) * 4.6
            snapshot.overParticles.append(StageParticle(position: CGPoint(x: x, y: y), color: color, size: theme.particles.queuedSize, style: .message, owner: owner))
        }
    }

    /// How many dots show `queued` messages.
    public nonisolated static func pileSize(for queued: Int64) -> Int {
        guard queued > 8 else { return Int(max(queued, 0)) }
        return min(8 + Int(4 * log2(Double(queued) / 8)), 30)
    }

    // MARK: Labels

    private func label(of module: StageModule, tile: PlacedTile, face: CGRect, current: Bool) -> TileLabel {
        var label = TileLabel()
        // Text too small to read isn't drawn.
        let anchor = face.labelAnchor(heading: camera.heading), scale = scale(at: anchor)
        var origin = CGPoint(x: anchor.x, y: anchor.y + theme.tiles.depth + theme.labels.gap)
        func line(_ string: String, _ font: StageFont, _ color: StageColor) -> StageText {
            StageText(string, at: origin, of: anchor, font: font, color: color, tile: module.key)
        }
        if scale * theme.labels.titleFont.size >= theme.labels.smallestTitle {
            label.title = line(tile.title, theme.labels.titleFont, current ? theme.colors.title : theme.colors.detail)
        }
        guard scale * theme.labels.detailFont.size >= theme.labels.smallestDetail else { return label }
        origin.y += theme.labels.detailLineHeight
        label.detail = line(tile.detail, theme.labels.detailFont, theme.colors.detail)
        origin.y += theme.labels.noteLineHeight
        let note: (String, StageColor)? = module.isRemoved ? ("to be removed", theme.colors.error)
            : module.isProposed ? ("proposed", theme.colors.proposed)
            : module.isChanged ? ("changed", theme.colors.proposed)
            : module.isBeingEdited ? ("being edited", theme.colors.editing)
            : module.isNew ? ("not running yet", theme.colors.detail)
            : nil
        if let (text, color) = note {
            label.note = line(text, theme.labels.rateFont, color)
            return label
        }
        guard current else { return label }
        var rate = StageFormat.rate(module.role == .source || module.counts.received == 0 && module.counts.emitted > 0
            ? module.rate(.emitted) : module.rate(.received))
        if module.counts.queued > 0 { rate += ", \(StageFormat.count(module.counts.queued)) queued" }
        // Refusals at its gate say so where they happen; the hover card says why.
        let denied = module.rate(.denied)
        if denied > 0 { rate += ", \(StageFormat.rate(denied)) denied" }
        label.note = line(rate, theme.labels.rateFont, denied > 0 ? theme.colors.error : tile.color)
        return label
    }

    // MARK: Pointer and gestures

    /// How many view points a world unit takes at a point on the ground: with the view tilted, more the nearer it is.
    private func scale(at world: CGPoint) -> CGFloat { camera.scale(at: world, in: viewSize) }

    /// How tall a tile stands now.
    func height(of key: String) -> CGFloat { tileFlows[key]?.height.value(at: time) ?? 0 }

    /// What's at `point`, in view points: a tile (or its label) before a wire.
    public func hit(at point: CGPoint) -> StageHit? { hit(along: camera.ray(through: point, in: viewSize)) }

    /// What a line of sight meets first: a tile, by its top or its side, or its label; before a wire on the ground.
    public func hit(along ray: StageRay) -> StageHit? { meeting(ray)?.hit }

    /// Something of this pipeline's that a line of sight meets, and how far along it, to tell which of two is in front.
    struct Meeting {
        var hit: StageHit
        var distance: Double
    }

    func meeting(_ ray: StageRay) -> Meeting? {
        var nearest: Meeting?
        for key in order.reversed() {
            guard let tile = tiles[key], let reach = ray.reach(upTo: Double(height(of: key))) else { continue }
            let face = CGRect(origin: tile.frame.origin, size: tile.size)
            let ends = [reach.lowerBound, reach.upperBound].map { distance -> CGPoint in
                let under = ray.ground(under: distance)
                return CGPoint(x: under.x - face.midX, y: under.y - face.midY)
            }
            guard let entry = tile.shape.entry(from: ends[0], to: ends[1], size: tile.size) else { continue }
            let distance = reach.lowerBound + (reach.upperBound - reach.lowerBound) * Double(entry)
            if distance < nearest?.distance ?? .infinity { nearest = Meeting(hit: .tile(key), distance: distance) }
        }
        guard let world = ray.point(), let onGround = ray.reach(upTo: 0)?.lowerBound else { return nearest }
        if let nearest, nearest.distance < onGround { return nearest }
        return (label(along: ray) ?? wire(at: world)).map { Meeting(hit: $0, distance: onGround) } ?? nearest
    }

    /// The tile whose label a line of sight goes through, turned to face the camera as it's drawn.
    private func label(along ray: StageRay) -> StageHit? {
        let point = camera.viewPoint(along: ray, in: viewSize), sight = Sight(camera, in: viewSize)
        for key in order.reversed() {
            guard let tile = tiles[key] else { continue }
            let face = CGRect(origin: tile.frame.origin, size: tile.size)
            let anchor = face.labelAnchor(heading: camera.heading)
            let label = CGRect(x: anchor.x, y: anchor.y + theme.tiles.depth, width: tile.labelWidth, height: theme.labels.height)
            if sight.area(ofLabel: label, of: anchor).contains(point) { return .tile(key) }
            // The types at the pipeline's edge are the tile's too, so its card gives them in full.
            if let crossing = crossings[key] {
                let place = crossing.labelPlace(from: crossing.edge(of: face, shape: tile.shape), heading: camera.heading)
                let size = theme.labels.detailFont.size
                let label = CGRect(x: place.origin.x, y: place.origin.y - size, width: crossing.labelWidth, height: size * 1.4)
                if sight.area(ofLabel: label, of: place.anchor).contains(point) { return .tile(key) }
            }
        }
        return nil
    }

    /// The wire within a few points of a point on the ground.
    private func wire(at world: CGPoint) -> StageHit? {
        let reach = 5 / scale(at: world) + 1
        var best: (key: String, distance: CGFloat)?
        for (key, wire) in wires {
            let distance = wire.distance(to: world)
            if distance <= reach, distance < best?.distance ?? .infinity { best = (key, distance) }
        }
        return best.map { .wire($0.key) }
    }

    public func hover(at point: CGPoint?) {
        guard let point else {
            if hovered != nil { hovered = nil }
            return
        }
        pointer = point
        let hit = hit(at: point)
        if hit != hovered { hovered = hit }
    }

    /// A click: selects the tile under it, or clears the selection. ⌘ adds or removes one tile, as in Finder.
    public func click(at point: CGPoint, modifiers: StageModifiers = []) {
        // A real message, or a probe's mark, opens in the probe's panel.
        if let opened = tracer(at: point) {
            openings += 1
            openedMessage = OpenedMessage(id: openings, probe: opened.probe, message: opened.message)
            return
        }
        guard case .tile(let key)? = hit(at: point) else {
            if !modifiers.contains(.command) { selection = [] }
            return
        }
        if modifiers.contains(.command) {
            if selection.contains(key) { selection.remove(key) } else { selection.insert(key) }
        } else {
            selection = [key]
        }
    }

    /// Scrolling moves the view, as content dragged by `offset` view points, with the pointer now at `point`, or the middle.
    public func pan(by offset: CGVector, to point: CGPoint? = nil) {
        cameraEasing = nil
        cameraMoved = true
        camera = camera.panned(by: offset, to: point ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), in: viewSize)
    }

    /// Pinching zooms around the pointer, following the fingers. Going on past the closest zoom over a tile opens its
    /// text beside the canvas (design, section 2).
    public func zoom(by factor: CGFloat, at point: CGPoint) {
        cameraEasing = nil
        cameraMoved = true
        if factor > 1, camera.scale >= Camera.maximumScale * 0.999 {
            pastClosest *= factor
            if pastClosest > 1.6, case .tile(let key)? = hit(at: point) {
                pastClosest = 1
                requestText(at: key)
            }
        } else if factor < 1 {
            pastClosest = 1
        }
        camera = camera.zoomed(by: factor, at: point, in: viewSize)
    }

    /// Zooms in or out a step around the middle, eased.
    public func step(zoomingIn: Bool) {
        // Zooming in a step at the closest zoom opens the selected module's text.
        if zoomingIn, destination.scale >= Camera.maximumScale * 0.999, let key = order.first(where: selection.contains) {
            requestText(at: key)
            return
        }
        let target = destination.zoomed(by: zoomingIn ? 1.5 : 1 / 1.5, at: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), in: viewSize)
        cameraMoved = true
        move(to: target)
    }

    /// Shows the whole pipeline, eased, and follows its layout again.
    public func fit() {
        cameraMoved = sharedCamera != nil
        move(to: destination.fitting(bounds, in: viewSize))
    }

    /// Where the camera is going, or is. Drawn as part of the Continuum, it's the Continuum's: a move of the stage's own,
    /// begun by laying it out before it was, no longer counts.
    private var destination: Camera { sharedCamera ?? cameraEasing?.to ?? camera }

    /// The camera now, for tests and overlays.
    public var currentCamera: Camera { camera }

    /// The size of the view it was last drawn in, in points.
    public var currentViewSize: CGSize { viewSize }

    /// Shows a module: selects its tile and eases the camera to centre it, close enough to read.
    @discardableResult
    public func show(_ key: String) -> Bool {
        guard let tile = tiles[key] else { return false }
        selection = [key]
        let middle = CGPoint(x: tile.frame.minX + tile.size.width / 2, y: tile.frame.minY + tile.frame.height / 2)
        let target = destination.moved(to: middle, scale: min(max(destination.scale, 1), Camera.maximumScale))
        cameraMoved = true
        move(to: target)
        return true
    }

    /// The modules it has tiles for, by key, in the order they're written.
    public var tileKeys: [String] { order }

    /// Whether it has been laid out, so it has tiles to show.
    public var isLaidOut: Bool { !tiles.isEmpty }

    /// Where a tile's face is shown, in view points.
    public func viewFrame(of key: String) -> CGRect? {
        guard let tile = tiles[key] else { return nil }
        return camera.viewRect(CGRect(origin: tile.frame.origin, size: tile.size), standing: height(of: key), in: viewSize)
    }

    /// Tiles and wires for VoiceOver, with what each is doing.
    public func accessibilityItems() -> [StageAccessibilityItem] {
        var items: [StageAccessibilityItem] = []
        rebuildShown()
        for module in shownModules {
            guard let frame = viewFrame(of: module.key) else { continue }
            let role = module.role?.rawValue ?? "module"
            let rate = module.isNew ? ", not running yet" : isCurrent ? ", \(StageFormat.rate(module.rate(.received))) in" : ""
            items.append(StageAccessibilityItem(hit: .tile(module.key), label: "\(module.label), \(module.verb) \(role)\(rate)", frame: frame))
        }
        for link in shownLinks {
            guard let wire = wires[link.key], let from = shownModule(link.from), let to = shownModule(link.to) else { continue }
            let box = wire.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            let rate = isCurrent ? ", \(StageFormat.rate(link.live?.rate ?? 0))" : ""
            items.append(StageAccessibilityItem(
                hit: .wire(link.key), label: "Wire from \(from.label) to \(to.label)\(link.port == .errors ? ", errors only" : "")\(rate)",
                frame: camera.viewRect(box.insetBy(dx: -2, dy: -2), in: viewSize)
            ))
        }
        return items
    }

    // MARK: What's shown

    /// The modules shown now, in the order they're written.
    public var modules: [StageModule] {
        rebuildShown()
        return shownModules
    }

    /// The links shown now.
    public var links: [StageLink] {
        rebuildShown()
        return shownLinks
    }

    public func module(_ key: String) -> StageModule? {
        rebuildShown()
        return shownModule(key)
    }

    public func link(_ key: String) -> StageLink? {
        rebuildShown()
        return linkIndex[key].map { shownLinks[$0] }
    }

    private func shownModule(_ key: String) -> StageModule? {
        moduleIndex[key].map { shownModules[$0] }
    }

    /// Builds what's shown from the text's graph while the text is open, or else the running pipeline, with each
    /// module's and link's running counterpart by key.
    private func rebuildShown() {
        let liveModules = Dictionary(pipeline.modules.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let liveLinks = Dictionary(pipeline.links.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        if let text = textGraph {
            let running = pipeline.state.isLoaded && !pipeline.modules.isEmpty
            let file = URL(fileURLWithPath: text.file).standardizedFileURL.path
            shownModules = text.graph.modules.map { module in
                let live = liveModules[module.key]
                let mended = !text.current && text.changedLines.map { lines in
                    URL(fileURLWithPath: module.span.file).standardizedFileURL.path == file && lines.contains(module.span.startLine)
                } ?? false
                return StageModule(
                    key: module.key, label: module.module, verb: module.verb, name: module.name, role: module.verbRole,
                    inflections: module.inflections, graph: module, live: live, isNew: running && live == nil, isBeingEdited: mended
                )
            }
            shownLinks = text.graph.links.map { link in
                let live = liveLinks[link.key]
                return StageLink(
                    key: link.key, from: link.from, to: link.to, input: link.input, port: link.linkPort, types: link.types,
                    live: live, isNew: running && live == nil
                )
            }
        } else {
            let graphModules = Dictionary((pipeline.graph?.modules ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            shownModules = pipeline.modules.map { module in
                StageModule(
                    key: module.key, label: module.label, verb: module.verb, name: module.name, role: module.role,
                    inflections: module.inflections, graph: graphModules[module.key], live: module, isNew: false, isBeingEdited: false
                )
            }
            shownLinks = pipeline.links.map { link in
                StageLink(key: link.key, from: link.from, to: link.to, input: link.input, port: link.port, types: link.types, live: link, isNew: false)
            }
        }
        if let proposal { overlay(proposal, liveModules: liveModules, liveLinks: liveLinks) }
        reading.read(proposal?.graph ?? textGraph?.graph ?? pipeline.graph)
        moduleIndex = Dictionary(shownModules.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        linkIndex = Dictionary(shownLinks.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Shows a proposal's graph in place of what's shown: modules it adds as ghosts, those it changes marked, and those
    /// it takes out kept where they are, marked to be removed.
    private func overlay(_ proposal: ProposalGraph, liveModules: [String: MeepModule], liveLinks: [String: MeepLink]) {
        let before = Dictionary(shownModules.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let linksBefore = Set(shownLinks.map(\.key))
        let after = Set(proposal.graph.modules.map(\.key))
        var modules = proposal.graph.modules.map { module in
            let old = before[module.key]
            var shown = StageModule(
                key: module.key, label: module.module, verb: module.verb, name: module.name, role: module.verbRole,
                inflections: module.inflections, graph: module, live: liveModules[module.key], isNew: old?.isNew ?? false, isBeingEdited: false
            )
            shown.isProposed = proposal.added.contains(module.key) || old == nil
            if let was = old?.graph {
                shown.isChanged = was.parameters.map(\.text) != module.parameters.map(\.text)
                    || was.modifiers.map { "\($0.name)=\($0.value ?? "")" } != module.modifiers.map { "\($0.name)=\($0.value ?? "")" }
                    || was.name != module.name || was.verb != module.verb
            }
            return shown
        }
        var links = proposal.graph.links.map { link in
            var shown = StageLink(
                key: link.key, from: link.from, to: link.to, input: link.input, port: link.linkPort, types: link.types,
                live: liveLinks[link.key], isNew: false
            )
            shown.isProposed = !linksBefore.contains(link.key)
            return shown
        }
        for (index, old) in shownModules.enumerated() where !after.contains(old.key) {
            var removed = old
            removed.isRemoved = true
            // After the one it followed, which is there by now, since order decides where tiles go.
            let place = index == 0 ? nil : modules.firstIndex { $0.key == shownModules[index - 1].key }
            modules.insert(removed, at: place.map { $0 + 1 } ?? 0)
        }
        let kept = Set(modules.map(\.key))
        for old in shownLinks where !links.contains(where: { $0.key == old.key }) && kept.contains(old.from) && kept.contains(old.to)
            && (!after.contains(old.from) || !after.contains(old.to)) {
            var removed = old
            removed.isRemoved = true
            links.append(removed)
        }
        shownModules = modules
        shownLinks = links
    }

    /// Draws proposed edits over what's shown, or with nil, stops.
    public func show(proposal: ProposalGraph?) {
        guard proposal != self.proposal else { return }
        self.proposal = proposal
    }

    // MARK: The text beside it

    /// Draws the text's graph instead of the running one, or the running one again with nil. Keys in `renamed`, old to
    /// new, move their tiles first, so each keeps its place.
    public func show(text graph: TextGraph?, renamed: [String: String]? = nil) {
        if let renamed, !renamed.isEmpty { rename(renamed) }
        guard graph != textGraph else { return }
        textGraph = graph
        if graph == nil { pointedFromText = nil }
    }

    /// Moves everything kept by key from old keys to new ones, all at once, so two keys can swap.
    private func rename(_ keys: [String: String]) {
        func key(_ old: String) -> String { keys[old] ?? old }
        func linkKey(_ old: String) -> String {
            let ends = old.split(separator: ">", maxSplits: 1).map(String.init)
            return ends.count == 2 ? "\(key(ends[0]))>\(key(ends[1]))" : old
        }
        tiles = Dictionary(tiles.map { (key($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        order = order.map(key)
        crossings = Dictionary(crossings.map { (key($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        let nodes = Dictionary(keys.map { (PlacedCrossing.node(for: $0.key), PlacedCrossing.node(for: $0.value)) }, uniquingKeysWith: { a, _ in a })
        crossingPlaces = Dictionary(crossingPlaces.map { (nodes[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        tileFlows = Dictionary(tileFlows.map { (key($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        wireFlows = Dictionary(wireFlows.map { (linkKey($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        bends = Dictionary(bends.map { (linkKey($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        oldBends = Dictionary(oldBends.map { (linkKey($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        backward = Set(backward.map(linkKey))
        wires = Dictionary(wires.map { (linkKey($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        selection = Set(selection.map(key))
        switch hovered {
        case .tile(let old): hovered = .tile(key(old))
        case .wire(let old): hovered = .wire(linkKey(old))
        case nil: break
        }
        if let pointed = pointedFromText { pointedFromText = key(pointed) }
    }

    /// Selects modules, as from the text's cursor, easing the view to the first if it's out of sight.
    public func select(_ keys: Set<String>, reveal: Bool = true) {
        if selection != keys { selection = keys }
        guard reveal, let first = order.first(where: keys.contains) else { return }
        self.reveal(first)
    }

    /// Eases the view just enough to bring a tile into sight, at the same zoom.
    public func reveal(_ key: String) {
        guard let tile = tiles[key], viewSize.width > 0 else { return }
        let target = destination
        let face = CGRect(origin: tile.frame.origin, size: tile.size)
        let shown = target.viewRect(face, in: viewSize)
        let room = CGRect(origin: .zero, size: viewSize).insetBy(dx: 24, dy: 24)
        guard !room.contains(shown) else { return }
        cameraMoved = true
        move(to: target.moved(to: CGPoint(x: face.midX, y: face.midY), scale: target.scale))
    }

    /// Asks for the text beside the canvas, scrolled to `key`'s line.
    public func requestText(at key: String?) {
        textRequests += 1
        textRequest = TextRequest(id: textRequests, key: key)
    }

    /// Asks for the C# of `key`'s inflection beside the canvas.
    public func requestCode(at key: String) {
        textRequests += 1
        codeRequest = TextRequest(id: textRequests, key: key)
    }

    // MARK: Dragging tiles

    /// A tile being dragged is under the pointer at `point`: its ghost follows the pointer, and the tile it would go
    /// under is lit, if it can go there.
    public func dragTile(_ key: String, to point: CGPoint) {
        draggedTile = (key, point)
        if case .tile(let target)? = hit(at: point), canMove(key, under: target) {
            dropTarget = .tile(target)
        } else {
            dropTarget = nil
        }
    }

    /// The drag has ended: the tile it would go under, if it's over one it can go under.
    public func endTileDrag() -> String? {
        defer {
            draggedTile = nil
            dropTarget = nil
        }
        guard case .tile(let target)? = dropTarget else { return nil }
        return target
    }

    /// Whether a module can go under another: not under itself, anything under it, or where it is already.
    public func canMove(_ key: String, under target: String) -> Bool {
        guard key != target, let module = shownModule(key), shownModule(target) != nil else { return false }
        if module.graph?.under == target { return false }
        var children: [String: [String]] = [:]
        for shown in shownModules {
            if let under = shown.graph?.under { children[under, default: []].append(shown.key) }
        }
        var frontier = [key]
        while let next = frontier.popLast() {
            for child in children[next] ?? [] {
                if child == target { return false }
                frontier.append(child)
            }
        }
        return true
    }

    /// The dragged tile's ghost, under the pointer, above everything else.
    private func drawDraggedTile(into snapshot: inout StageSnapshot) {
        guard let (key, point) = draggedTile, let tile = tiles[key] else { return }
        let world = camera.worldPoint(point, in: viewSize)
        let frame = CGRect(x: world.x - tile.size.width / 2, y: world.y - tile.size.height / 2, width: tile.size.width, height: tile.size.height)
        snapshot.tiles.append(StageTile(id: "\(key).dragged", shape: tile.shape, frame: frame, color: tile.color, isGhost: true))
    }

    // MARK: Probes and real messages

    /// A probe's colour in the current theme, by the order it was opened in.
    public static func color(ofProbe index: Int) -> StageColor {
        Theme.current.particles.probeColor(index)
    }

    /// How long a real message takes to cross its wire.
    static let tracerSeconds = 1.0

    /// Shows a message sent into a module arriving at it.
    public func traceInjection(into key: String) {
        injections.append((key, time))
    }

    /// Each probe's mark, and its recent messages as tracers along the wires they took; messages sent in, arriving.
    private func drawProbes(into snapshot: inout StageSnapshot, faces: [String: CGRect]) {
        drawnTracers.removeAll(keepingCapacity: true)
        let now = ProcessInfo.processInfo.systemUptime
        for probe in probes {
            let color = theme.particles.probeColor(probe.colorIndex)
            // The mark: at the module's outlet, or half way along the wire.
            var mark: CGPoint?
            switch probe.target {
            case .module(let key):
                if let face = faces[key], let tile = tiles[key] {
                    mark = CGPoint(x: face.midX + tile.shape.rightEdge(atY: 0, size: tile.size) + 4, y: face.midY)
                }
            case .wire(let key):
                if let wire = wires[key] { mark = wire.point(at: wire.length / 2).point }
            }
            if let mark {
                snapshot.overParticles.append(StageParticle(position: mark, color: color, size: theme.particles.probeMarkSize, style: .tracer, owner: "probe:\(probe.id)"))
                drawnTracers.append((OpenedMessage(id: 0, probe: probe.id, message: nil), mark))
            }
            // Its messages, each crossing the wires it took.
            let recent = probe.arrivals.filter { now - $0.time < Self.tracerSeconds }.suffix(16)
            let routes: [StageWire] = switch probe.target {
            case .wire(let key): wires[key].map { [$0] } ?? []
            case .module(let key): shownLinks.filter { $0.from == key }.compactMap { wires[$0.key] }
            }
            for arrival in recent {
                let progress = CGFloat((now - arrival.time) / Self.tracerSeconds)
                let tint = arrival.isError ? theme.colors.error.mixed(with: color, by: 0.3) : color
                for wire in routes where wire.kind != .errors || arrival.isError {
                    let point = wire.point(at: wire.length * min(max(progress, 0), 1)).point
                    snapshot.overParticles.append(StageParticle(position: point, color: tint, size: theme.particles.tracerSize, style: .tracer, owner: "tracer:\(arrival.id)"))
                    drawnTracers.append((OpenedMessage(id: 0, probe: probe.id, message: arrival.id), point))
                }
            }
        }
        // Messages sent in, along the wires into their module, or out of a source.
        injections.removeAll { time - $0.time > Self.tracerSeconds * 1.5 }
        for injection in injections {
            let into = shownLinks.filter { $0.to == injection.key }.compactMap { wires[$0.key] }
            let out = shownLinks.filter { $0.from == injection.key }.compactMap { wires[$0.key] }
            let progress = CGFloat((time - injection.time) / Self.tracerSeconds)
            for wire in into.isEmpty ? out : into {
                let point = wire.point(at: wire.length * min(max(progress, 0), 1)).point
                snapshot.overParticles.append(StageParticle(position: point, color: theme.particles.injected, size: theme.particles.injectedSize, style: .tracer, owner: "injected"))
            }
        }
    }

    /// The probe mark or real message drawn nearest `point`, in view points, if one is close enough to click.
    public func tracer(at point: CGPoint) -> (probe: UUID, message: String?)? {
        let world = camera.worldPoint(point, in: viewSize)
        let reach = 7 / scale(at: world) + 1
        var best: (OpenedMessage, CGFloat)?
        for drawn in drawnTracers {
            let distance = hypot(drawn.position.x - world.x, drawn.position.y - world.y)
            if distance <= reach, distance < best?.1 ?? .infinity { best = (drawn.opened, distance) }
        }
        return best.map { ($0.0.probe, $0.0.message) }
    }

    /// The modules and wires a message sent into `key` would take: everything downstream, along wires that carry
    /// messages that aren't errors.
    public func path(from key: String) -> Set<String> {
        var lit: Set<String> = [key]
        var frontier = [key]
        while let next = frontier.popLast() {
            for link in shownLinks where link.from == next && link.port != .errors {
                lit.insert(link.key)
                if lit.insert(link.to).inserted { frontier.append(link.to) }
            }
        }
        return lit
    }

    private func mix(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t, width: b.width, height: b.height)
    }
}
