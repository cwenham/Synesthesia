import ContinuumKit
import CoreGraphics
import FlowKit
import LayoutKit
import Foundation
import MeepClient
import Observation

/// Something on the Continuum's canvas under the pointer.
public enum ContinuumHit: Hashable, Sendable {
    /// A host's plate or node, by its name.
    case host(String)
    /// A pipeline's plate, by its address.
    case pipeline(MeepAddress)
    /// A tile or wire of a pipeline drawn in full.
    case inside(MeepAddress, StageHit)
    /// A flow between pipelines, by its ``MeshFlow/id``, or between hosts drawn as nodes, as `hosts:<from>><to>`.
    case flow(String)
    /// An endpoint on the boundary, by its ``BoundaryEndpoint/id``.
    case endpoint(String)

    /// The address of what was hit: a host, a pipeline, or a module; nil for a flow or the boundary.
    public var address: MeepAddress? {
        switch self {
        case .host(let name): MeepAddress(host: name)
        case .pipeline(let address): address
        case .inside(let address, .tile(let key)): address.module(key)
        case .inside(let address, .wire): address
        case .flow, .endpoint: nil
        }
    }

    /// What was hit, in words: an address, or a flow's or endpoint's ID.
    public var description: String {
        switch self {
        case .flow(let id): "flow \(id)"
        case .endpoint(let id): "boundary \(id)"
        default: address?.description ?? ""
        }
    }
}

/// The levels of the zoom ladder the canvas draws (design, section 2): 3 to 6.
public enum ZoomLevel: String, Sendable, Comparable {
    /// The edge of the Continuum: hosts as nodes, and the endpoints outside Meep round them.
    case boundary
    /// Hosts as plates with their pipelines on them, and the flows between them.
    case mesh
    /// One host's pipelines as districts.
    case host
    /// One pipeline's modules as tiles.
    case pipeline

    private var rank: Int { self == .boundary ? -1 : self == .mesh ? 0 : self == .host ? 1 : 2 }
    public static func < (a: ZoomLevel, b: ZoomLevel) -> Bool { a.rank < b.rank }
}

/// The whole Continuum as one stage, in one continuous zoom like a map (design, section 2, Q1): zoomed out, each host
/// is a node of the mesh; closer, a plate with its pipelines on it as districts, packed by size; closer still, each
/// district shows its pipeline's tiles, wires and particles, drawn by the pipeline's own ``PipelineStage`` in the same
/// world and through the same camera, so nothing jumps between levels. Each level is drawn from the same model,
/// rolled up further.
///
/// It also tells the planner what's shown (``MeepPipeline/shownAs``), so each host is asked only for what's on screen,
/// at a detail that suits its size there (design, section 4).
@MainActor @Observable
public final class ContinuumStage {
    public let continuum: Continuum

    /// What the pointer is over.
    public private(set) var hovered: ContinuumHit?
    /// Where the pointer is, in view points.
    public private(set) var pointer: CGPoint = .zero
    /// What the view is about: the pipeline or host it has settled on, or nil for the mesh.
    public private(set) var focus: MeepAddress?
    /// The level the view is at, from what it's settled on.
    public internal(set) var level: ZoomLevel = .mesh
    /// Called when the person has moved the view and it has settled on something else, for the app to select it.
    @ObservationIgnored public var onFocus: ((MeepAddress?) -> Void)?
    /// A plate clicked, for the app to select.
    @ObservationIgnored public var onSelect: ((MeepAddress) -> Void)?
    /// Whether it's showing. While it is, each frame says what's on screen (``MeepPipeline/shownAs``), which is what the
    /// hosts are asked for.
    @ObservationIgnored public private(set) var isActive = true
    /// The focus it was last given by ``show(_:animated:)-(ViewFocus,_)``, to hand back whole while it's still about that.
    @ObservationIgnored private var givenFocus: ViewFocus?
    /// What's selected, drawn lit: a host or a pipeline.
    @ObservationIgnored public var selected: MeepAddress?

    @ObservationIgnored var stages: [String: PipelineStage] = [:]
    @ObservationIgnored var hostPlaces: [String: Placed] = [:]
    @ObservationIgnored var districtPlaces: [String: Placed] = [:]
    @ObservationIgnored var everything: CGRect = .zero
    @ObservationIgnored private var signature = ""
    /// Whether what they're packed by may have changed.
    @ObservationIgnored private var needsPacking = true
    /// Each host with its pipelines, and their stages, listed again when any come or go.
    @ObservationIgnored private var listed: [(host: MeepHost, pipelines: [(MeepPipeline, PipelineStage)])] = []
    @ObservationIgnored private let listWatch = ChangeWatch()
    /// The flows between hosts, which pull them together: which hosts, and whether seen, not how busy, so the mesh moves only when
    /// what talks to what changes.
    @ObservationIgnored private var edges: [ForceLayout.Edge] = []

    /// The flows and the boundary, worked out from the Continuum four times a second: views beside the canvas read
    /// them from here rather than working them out on every update.
    public private(set) var flowMap = FlowMap()
    @ObservationIgnored private let flowFollower = FlowFollower()
    @ObservationIgnored private var groupsAt: Double = -.infinity
    /// The Raft groups among the hosts, the lines between their members, and where each pipeline they share stands,
    /// worked out with the flows.
    public private(set) var groups: [DaemonGroup] = []
    @ObservationIgnored private(set) var groupLines: [GroupLine] = []
    @ObservationIgnored private(set) var standings: [String: PipelineStanding] = [:]
    /// Each endpoint's place round the edge, as a point eased like a plate, and its angle.
    @ObservationIgnored var endpointPlaces: [String: Placed] = [:]
    @ObservationIgnored var endpointAngles: [String: Double] = [:]
    @ObservationIgnored var boundarySignature = ""
    @ObservationIgnored var boundaryIsStale = true
    /// Endpoints' rates in words, until the flows change.
    @ObservationIgnored var endpointLines: [String: String] = [:]
    /// Where the mesh's hosts are, with room for their headers: the region the boundary sits round.
    @ObservationIgnored var meshBounds: CGRect = .zero
    /// Particles along each flow and boundary link, worked out in points on screen.
    @ObservationIgnored var flowParticles: [String: Flow] = [:]
    /// What was drawn last frame, for the pointer: flows' paths and endpoints' markers, in world units.
    @ObservationIgnored var drawnFlows: [(id: String, wire: StageWire)] = []
    @ObservationIgnored var drawnEndpoints: [(id: String, frame: CGRect)] = []

    /// Which way the camera looks, which eases in its own time.
    private var attitudeEasing = AttitudeEasing()
    @ObservationIgnored var camera = Camera(scale: 0.1)
    /// Where the camera is going and how close.
    @ObservationIgnored var cameraEasing: Easing<Camera>?
    @ObservationIgnored var viewSize: CGSize = .zero
    @ObservationIgnored var time: Double = 0
    @ObservationIgnored private var fitted = false
    /// Waiting to show something once the view has a size.
    @ObservationIgnored var pendingShow: MeepAddress??
    /// Waiting to show the boundary once the view has a size.
    @ObservationIgnored var pendingBoundary = false
    /// When the person last moved the view; it settles on a focus a moment after.
    @ObservationIgnored var movedAt: Double?
    /// Whether the view keeps showing its focus whole as hosts and pipelines come and go, until the person moves it.
    @ObservationIgnored private var followsLayout = true
    @ObservationIgnored private var pastClosest: CGFloat = 1

    @ObservationIgnored public private(set) var theme = Theme.current
    @ObservationIgnored private var starSpeed: Double = 0
    @ObservationIgnored private var starTravel: Double = 0
    @ObservationIgnored private var starOpacity: Float = 0

    /// Where something is, and where it was, while it eases to a new place.
    struct Placed {
        var frame: CGRect
        var from: CGRect?
        var start: Double

        func at(_ time: Double) -> CGRect {
            guard let from else { return frame }
            let easing = Easing(from: from, to: frame, start: start, duration: 0.8)
            return easing.value(at: time)
        }
    }

    public init(continuum: Continuum) {
        self.continuum = continuum
    }

    // MARK: Pipelines' stages

    /// The stage that draws a pipeline, made the first time it's asked for. It shares this stage's world and camera.
    public func stage(for pipeline: MeepPipeline) -> PipelineStage {
        if let stage = stages[pipeline.id], stage.pipeline === pipeline { return stage }
        let stage = PipelineStage(pipeline: pipeline, host: continuum.host(pipeline.host))
        // The pipeline says where to look and how closely; the tilt stays the Continuum's.
        stage.cameraMover = { [weak self] target in
            guard let self else { return }
            ease(to: destination.moved(to: target.center, scale: target.scale))
        }
        if viewSize.width > 0 { stage.share(camera, viewSize: viewSize) }
        stages[pipeline.id] = stage
        signature = ""
        return stage
    }

    /// The stage of the pipeline the view is about, at the pipeline level.
    public var focusedStage: PipelineStage? {
        guard level == .pipeline, let focus, let pipeline = continuum.pipeline(at: focus) else { return nil }
        return stage(for: pipeline)
    }

    /// The pipeline drawn in full under `point`, in view points, if its tiles are showing: the one whose tile or wire is
    /// there, which when tilted may stand in front of another's district, or else the one whose district is.
    public func pipelineStage(at point: CGPoint) -> PipelineStage? {
        let ray = camera.ray(through: point, in: viewSize), sight = sight
        guard let pipeline = inside(along: ray, sight: sight)?.pipeline ?? district(along: ray, sight: sight, reachable: true) else { return nil }
        let stage = stage(for: pipeline)
        stage.share(camera, viewSize: viewSize)
        return stage
    }

    // MARK: Each frame

    /// Everything to draw at `time`, in seconds on a steady clock, in a view of `size` points.
    public func frame(at time: Double, viewSize size: CGSize) -> StageSnapshot {
        let elapsed = self.time == 0 ? 0 : min(max(time - self.time, 0), 0.1)
        self.time = time
        if Theme.current != theme { theme = Theme.current; signature = "" }
        advanceStars(by: elapsed)
        let newMap = flowFollower.next(of: continuum, at: time, after: flowMap)
        if let newMap {
            flowMap = newMap
            boundaryIsStale = true
            endpointLines = [:]
        }
        let groupsAreDue = time - groupsAt > 0.25 || time < groupsAt
        if groupsAreDue {
            groupsAt = time
            followGroups()
        }
        if newMap != nil || groupsAreDue {
            let edges = hostEdges()
            if edges != self.edges {
                self.edges = edges
                needsPacking = true
            }
        }
        layOut()
        placeBoundary()
        if size != viewSize {
            let first = viewSize.width == 0
            viewSize = size
            if first || !fitted, size.width > 0 {
                fitted = true
                let target = pendingShow ?? nil
                pendingShow = nil
                if pendingBoundary, target == nil {
                    pendingBoundary = false
                    showBoundary(animated: false)
                } else {
                    show(target, animated: false)
                }
            } else if followsLayout, focus?.module == nil, let target = target(for: focus) {
                // The view changed size, as when what's above or below it changed: what it shows whole stays whole.
                if cameraEasing != nil {
                    cameraEasing = Easing(from: camera, to: target, start: time)
                } else {
                    camera = target
                }
            }
        }
        if let easing = cameraEasing {
            camera = easing.value(at: time)
            if easing.isDone(at: time) { cameraEasing = nil }
        }
        camera = looking(camera)
        settleIfStill()
        followBoundaryLevel()

        var snapshot = StageSnapshot()
        snapshot.camera = camera
        snapshot.time = time
        snapshot.theme = theme
        snapshot.starTravel = starTravel
        snapshot.starOpacity = starOpacity
        snapshot.starSpeed = starSpeed
        let look = theme.continuum
        let sight = sight
        // Hosts too small to read on screen become nodes of the mesh, fading across a range of zooms, all together so
        // the mesh is drawn one way at a time.
        let plate = plateness
        var nodeLabels: [NodeLabel] = []
        addContinuumRegion(opacity: plate, sight: sight, into: &snapshot)

        for host in continuum.hosts {
            guard let hostFrame = hostPlaces[host.name]?.at(time) else { continue }
            let reachable = host.isReachable
            let address = host.address
            let stroke = reachable ? look.hostStroke : look.unreachable
            if plate > 0 {
                snapshot.regions.append(StageRegion(
                    id: "host:\(host.name)", frame: hostFrame, cornerRadius: look.hostCorner,
                    fill: look.hostFill.with(alpha: look.hostFill.w * plate), stroke: stroke.with(alpha: plate),
                    strokeWidth: 1.6, isDashed: !reachable, isHovered: hovered == .host(host.name),
                    isSelected: selected == address
                ))
                addHostHeader(host, frame: hostFrame, opacity: plate, sight: sight, into: &snapshot)
            }
            if plate < 1 {
                if let label = addNode(host, frame: hostFrame, opacity: 1 - plate, sight: sight, into: &snapshot) { nodeLabels.append(label) }
            }

            for pipeline in host.pipelines {
                guard let frame = districtPlaces[pipeline.id]?.at(time) else { continue }
                let onScreen = sight.sees(frame) && plate > 0.05
                let tilesShown = showsTiles(in: frame, sight: sight)
                let detail: SubscriptionPlanner.Detail = !onScreen ? .listed
                    : level == .pipeline && focus == pipeline.address ? .full : tilesShown ? .modules : .totals
                if isActive, pipeline.shownAs != detail { pipeline.shownAs = detail }
                // Its flows: every second with its tiles showing, every 2 s as a district, every 5 s inside a node.
                let besideNode = hostFrame.insetBy(dx: -hostFrame.width, dy: -hostFrame.height)
                let nodeOnScreen = plate < 0.5 && sight.sees(besideNode)
                let flows: SubscriptionPlanner.FlowDetail = plate < 0.5 ? (nodeOnScreen ? .far : .none) : onScreen ? (tilesShown ? .close : .near) : .none
                if isActive, pipeline.flowsShownAs != flows { pipeline.flowsShownAs = flows }
                guard onScreen else { continue }
                addDistrict(pipeline, host: host, frame: frame, opacity: plate, tiles: tilesShown, sight: sight, into: &snapshot)
            }
        }
        drawnFlows = []
        addGroupLines(plate: plate, sight: sight, into: &snapshot)
        addFlows(plate: plate, sight: sight, elapsed: elapsed, into: &snapshot)
        let endpointLabels = addBoundary(plate: plate, sight: sight, elapsed: elapsed, into: &snapshot)
        placeNodeLabels(nodeLabels + endpointLabels, into: &snapshot)
        return snapshot
    }

    private func followGroups() {
        let now = continuum.groups
        if now != groups {
            groups = now
            groupLines = now.flatMap(GroupLine.lines)
        }
        // By where each pipeline is, since a pipeline's copies share its name.
        standings = [:]
        for group in now {
            for pipeline in group.pipelines {
                for copy in pipeline.copies {
                    guard let host = copy.host.flatMap(continuum.host) else { continue }
                    standings["\(host.name)/\(pipeline.name)"] = host.standing(of: pipeline.name, in: group)
                }
            }
        }
    }

    /// A node's or an endpoint's name and roll-up, waiting to be placed.
    struct NodeLabel {
        var texts: [StageText]
        /// Where the label and its node are on screen, in view points.
        var area: CGRect
        var node: CGRect
        /// Busier hosts' labels are placed first.
        var importance: Double
    }

    /// Places nodes' labels busiest first, leaving out any that would touch one placed already or another node, as
    /// labels along an axis are (the UX notes, "Keep labels from piling up"). A hidden one shows on hover.
    private func placeNodeLabels(_ labels: [NodeLabel], into snapshot: inout StageSnapshot) {
        var taken: [CGRect] = []
        for label in labels.sorted(by: { $0.importance > $1.importance }) {
            let hoveredHere = labels.count > 1 && hovered.map { hit in
                switch hit {
                case .endpoint(let id): label.texts.first?.tile == "endpoint:\(id)"
                default: label.texts.first?.tile == "node:\(hit.address?.host ?? "")"
                }
            } == true
            let clear = !taken.contains { $0.intersects(label.area) } && !labels.contains { $0.node != label.node && $0.node.intersects(label.area) }
            guard clear || hoveredHere else { continue }
            taken.append(label.area)
            snapshot.texts += label.texts
        }
    }

    /// What the camera sees now, and how large. What stands just below the view may reach into it.
    var sight: Sight { Sight(camera, in: viewSize, standing: theme.city.tallest) }

    /// Whether a pipeline is drawn as its tiles, rather than as a plate with blocks on it.
    public func showsTiles(_ pipeline: MeepPipeline) -> Bool {
        districtPlaces[pipeline.id].map { showsTiles(in: $0.at(time), sight: sight) } ?? false
    }

    /// The same for the district at `frame`: tilted, near ones show their tiles while far ones don't.
    func showsTiles(in frame: CGRect, sight: Sight) -> Bool {
        sight.scale(of: frame) >= theme.continuum.tilesFrom && plateness > 0.99
    }

    /// Whether tiles and wires at a point on the ground are big enough to point at: drawn from further out, but too small
    /// to aim at there, so the pointer finds their pipeline's plate instead.
    private func isReachable(at ground: CGPoint, sight: Sight) -> Bool {
        (sight.scale(at: ground) ?? 0) >= max(theme.continuum.tilesFrom, 0.3) && plateness > 0.99
    }

    /// Whether hosts are drawn as nodes of the mesh, being too small on screen to show their pipelines.
    public var drawsNodes: Bool { plateness < 0.5 }

    /// How much hosts are drawn as plates rather than nodes, from 0 to 1, from how wide they are on screen on average.
    var plateness: Float {
        let widths = hostPlaces.values.map(\.frame.width)
        guard !widths.isEmpty else { return 1 }
        let mean = widths.reduce(0, +) / CGFloat(widths.count)
        let look = theme.continuum
        return Float(smoothstep(look.nodeBelow, look.nodeBelow * 1.6, mean * camera.scale))
    }

    private func smoothstep(_ low: CGFloat, _ high: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - low) / (high - low), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func advanceStars(by elapsed: Double) {
        let field = theme.starfield
        starSpeed += (field.speed - starSpeed) * (1 - exp(-elapsed * 3))
        starTravel = (starTravel + starSpeed * elapsed).truncatingRemainder(dividingBy: 100)
        starOpacity += ((field.isOn ? 1 : 0) - starOpacity) * Float(1 - exp(-elapsed * 4))
        if !field.isOn, starOpacity < 0.002 { starOpacity = 0 }
    }

    /// `text` cut short to fit `width` view points in `font`.
    private func fitted(_ text: String, _ font: StageFont, width: CGFloat) -> String? {
        guard width > 24 else { return nil }
        return TextShaper.shared.truncated(text, font: font, width: width)
    }

    /// A host's name, roll-up and meters, just above its plate's top left, keeping their size on screen, so they never
    /// cover its pipelines.
    private func addHostHeader(_ host: MeepHost, frame: CGRect, opacity: Float, sight: Sight, into snapshot: inout StageSnapshot) {
        let look = theme.continuum
        let viewed = ViewedRect(frame, heading: camera.heading), corner = viewed.corner
        guard let scale = sight.scale(at: corner) else { return }
        let left = corner.x + 6 / scale
        let width = viewed.width - 12 / scale
        let titleFont = look.hostTitleFont.drawn(at: scale)
        let detailFont = look.detailFont.drawn(at: scale)
        let meterTop = corner.y - 14 / scale
        guard let title = fitted("\(host.title)  ·  \(host.kind.summary)", look.hostTitleFont, width: width * scale) else { return }
        let color = (host.isReachable ? theme.colors.title : theme.colors.detail).with(alpha: opacity)
        snapshot.texts.append(StageText(title, at: CGPoint(x: left, y: meterTop - 25 / scale), of: corner, font: titleFont, color: color))
        if let line = fitted(HostSummary(host, in: group(of: host)).line, look.detailFont, width: width * scale) {
            snapshot.texts.append(StageText(line, at: CGPoint(x: left, y: meterTop - 8 / scale), of: corner, font: detailFont,
                                            color: theme.colors.detail.with(alpha: opacity)))
        }
        // Meters: the cores its pipelines keep busy, and its connection against its budget.
        let meterWidth = min(width / 2 - 8 / scale, 220 / scale)
        if let headroom = host.headroom {
            addMeter(id: "cpu:\(host.name)", in: CGRect(x: left, y: meterTop, width: meterWidth, height: 5 / scale), of: corner, share: 1 - headroom.spare,
                     color: look.heat(1 - headroom.spare), opacity: opacity, into: &snapshot)
        }
        if let budget = host.budget, host.traffic.subscribed {
            addMeter(id: "budget:\(host.name)", in: CGRect(x: left + meterWidth + 14 / scale, y: meterTop, width: meterWidth, height: 5 / scale), of: corner,
                     share: host.traffic.bandwidth / budget, color: theme.roles.inlet.color, opacity: opacity, into: &snapshot)
        }
    }

    /// A meter that's part of a label of `anchor`, and turns to face the camera with it.
    private func addMeter(id: String, in track: CGRect, of anchor: CGPoint, share: Double, color: StageColor, opacity: Float, into snapshot: inout StageSnapshot) {
        let look = theme.continuum
        let height = track.height
        snapshot.regions.append(StageRegion(id: id + ".track", frame: track, cornerRadius: height / 2, fill: look.meterTrack.with(alpha: opacity),
                                            stroke: .zero, strokeWidth: 0, anchor: anchor))
        let filled = CGFloat(min(max(share, 0), 1)) * track.width
        guard filled > 0 else { return }
        snapshot.regions.append(StageRegion(id: id, frame: CGRect(x: track.minX, y: track.minY, width: max(filled, height), height: height),
                                            cornerRadius: height / 2, fill: color.with(alpha: opacity), stroke: .zero, strokeWidth: 0, anchor: anchor))
    }

    /// A host as a node of the mesh: a disc whose colour is how busy its cores are, with its name and rate below,
    /// returned to be placed once every node is drawn. Nothing for one that's out of the camera's sight.
    private func addNode(_ host: MeepHost, frame: CGRect, opacity: Float, sight: Sight, into snapshot: inout StageSnapshot) -> NodeLabel? {
        let look = theme.continuum
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard let scale = sight.scale(at: center) else { return nil }
        let radius = look.nodeSize / 2 / scale
        let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let busy = 1 - (host.headroom?.spare ?? 1)
        let color = host.isReachable ? look.heat(busy) : look.unreachable
        snapshot.regions.append(StageRegion(
            id: "node:\(host.name)", frame: disc,
            cornerRadius: radius, fill: look.hostFill.mixed(with: color, by: 0.25).with(alpha: opacity), stroke: color.with(alpha: opacity),
            strokeWidth: 2, isDashed: !host.isReachable, isHovered: hovered == .host(host.name), isSelected: selected == host.address,
            glow: host.isReachable ? Float(min(host.intake / 2000, 1)) * 0.5 : 0
        ))
        addLeaderRing(host, node: disc, gap: theme.groups.ringGap / scale, opacity: opacity, into: &snapshot)
        let titleWidth = TextShaper.shared.width(of: host.title, font: look.hostTitleFont) / scale
        let line = HostSummary(host, in: group(of: host)).short
        let lineWidth = TextShaper.shared.width(of: line, font: look.detailFont) / scale
        let texts = [
            StageText(host.title, at: CGPoint(x: center.x - titleWidth / 2, y: center.y + radius + 22 / scale), of: center,
                      font: look.hostTitleFont.drawn(at: scale), color: theme.colors.title.with(alpha: opacity), tile: "node:\(host.name)"),
            StageText(line, at: CGPoint(x: center.x - lineWidth / 2, y: center.y + radius + 39 / scale), of: center,
                      font: look.detailFont.drawn(at: scale), color: theme.colors.detail.with(alpha: opacity), tile: "node:\(host.name)"),
        ]
        let widest = max(titleWidth, lineWidth)
        let label = CGRect(x: center.x - widest / 2, y: center.y + radius + 4 / scale, width: widest, height: 40 / scale)
        return NodeLabel(texts: texts, area: sight.area(ofLabel: label, of: center), node: camera.viewRect(disc, in: viewSize), importance: host.intake + (host.isReachable ? 1 : 0))
    }

    /// A pipeline as a district on its host: a plate coloured by how busy it is, its name and roll-up at its top, and
    /// on it the pipeline itself, drawn in full when there's room, or its tiles as small blocks when not.
    private func addDistrict(_ pipeline: MeepPipeline, host: MeepHost, frame: CGRect, opacity: Float, tiles: Bool, sight: Sight, into snapshot: inout StageSnapshot) {
        let look = theme.continuum
        let current = host.isReachable && pipeline.state.isLive
        let busiest = pipeline.modules.map(\.load).max() ?? 0
        let heat = look.heat(busiest)
        // On standby it's where it should be: quiet, but not drawn as something that has gone.
        let waits = host.isReachable && pipeline.state == .standby
        let stroke: StageColor = waits ? look.districtStroke : !current ? look.unreachable : pipeline.errorRate > 0 ? theme.colors.error.mixed(with: look.districtStroke, by: 0.4)
            : look.districtStroke.mixed(with: heat, by: 0.35)
        snapshot.regions.append(StageRegion(
            id: "district:\(pipeline.id)", frame: frame, cornerRadius: look.districtCorner,
            fill: look.districtFill.mixed(with: heat, by: current ? Float(min(busiest, 1)) * 0.22 : 0).with(alpha: look.districtFill.w * opacity),
            stroke: stroke.with(alpha: opacity), strokeWidth: 1.2, isDashed: !current && !waits,
            isHovered: hovered == .pipeline(pipeline.address), isSelected: selected == pipeline.address
        ))

        // The header keeps its size on screen when zoomed out, and grows with the tiles when zoomed in, so it stays in
        // the room left for it then. Zoomed out, its two lines become one, so it doesn't cover the pipeline's first row;
        // further out still it does, so it has a plate behind it.
        let viewed = ViewedRect(frame, heading: camera.heading), corner = viewed.corner
        let width = viewed.width - look.districtPadding
        if let scale = sight.scale(at: corner), width * scale > 30 {
            let textScale = min(scale, 0.9)
            let inset = look.districtPadding * 0.5
            let top = 10 / textScale
            let titleFont = StageFont(size: look.titleFont.size / textScale, weight: look.titleFont.weight)
            let detailFont = StageFont(size: look.detailFont.size / textScale, weight: look.detailFont.weight, monospacedDigits: true)
            let title = TextShaper.shared.truncated(pipeline.name, font: look.titleFont, width: width * textScale)
            let hasRoom = top + (look.titleFont.size + 21) / textScale <= look.districtTop
            let beside = hasRoom ? 0 : TextShaper.shared.width(of: title, font: look.titleFont) + 10
            let lineWidth = width * textScale - beside
            let line = lineWidth < 40 ? "" : TextShaper.shared.truncated(PipelineSummaryLine(pipeline, current: current, standing: standing(of: pipeline)).line, font: look.detailFont, width: lineWidth)
            let bottom = top + (look.titleFont.size + (hasRoom ? 21 : 7)) / textScale
            // Seen at a tilt, it stands on the plate at its foot: far enough in that the plate's far edge isn't seen through it,
            // but never among the pipeline's tiles; and far enough across that the plate's left edge, leaning in as it goes back,
            // isn't either. What's right of its foot and below it on the page is so in the view.
            let nearer = max(bottom, min(bottom / max(cos(camera.pitch), 0.01), look.districtTop))
            let lean = camera.isFlat ? 0 : (camera.viewPoint(corner, in: viewSize).x - camera.viewPoint(viewed.point(across: 0, nearer: nearer), in: viewSize).x) / scale
            let shift = min(max(lean, 0), nearer)
            let foot = viewed.point(across: inset + shift, nearer: nearer)
            func place(_ across: CGFloat, _ down: CGFloat) -> CGPoint { CGPoint(x: foot.x + across, y: foot.y + down - bottom) }
            if bottom > look.districtHeader {
                snapshot.labelPlates.append(StageRegion(
                    id: "header:\(pipeline.id)", frame: CGRect(origin: place(1 / scale - inset, 1 / scale), size: CGSize(width: viewed.width - shift - 2 / scale, height: bottom)),
                    cornerRadius: look.districtCorner, fill: look.districtFill.with(alpha: 0.8 * opacity), stroke: .zero, strokeWidth: 0, anchor: foot
                ))
            }
            snapshot.texts.append(StageText(title, at: place(0, top + look.titleFont.size / textScale), of: foot, font: titleFont,
                                            color: (current ? theme.colors.title : theme.colors.detail).with(alpha: opacity)))
            snapshot.texts.append(StageText(line, at: place(beside / textScale, top + (look.titleFont.size + (hasRoom ? 15 : 0)) / textScale), of: foot,
                                            font: detailFont, color: theme.colors.detail.with(alpha: opacity)))
        }

        let stage = stage(for: pipeline)
        if tiles {
            stage.share(camera, viewSize: viewSize)
            let drawn = stage.frame(at: time, viewSize: viewSize)
            snapshot.tiles += drawn.tiles
            snapshot.wires += drawn.wires
            snapshot.arrows += drawn.arrows
            snapshot.streams += drawn.streams
            snapshot.particles += drawn.particles
            snapshot.overStreams += drawn.overStreams
            snapshot.overParticles += drawn.overParticles
            snapshot.texts += drawn.texts
        } else if showsBlocks(in: frame, sight: sight) {
            // Too small for tiles: each module a block in its role's colour, as on a map of a city.
            for tile in stage.tileFrames {
                let module = pipeline.module(tile.key)
                let glow = Float(min(module?.load ?? 0, 1))
                snapshot.regions.append(StageRegion(
                    id: "block:\(pipeline.id)/\(tile.key)", frame: tile.frame, cornerRadius: tile.shape == .circle ? tile.frame.height / 2 : 10,
                    fill: tile.color.with(alpha: (current ? 0.55 : 0.25) * opacity), stroke: tile.color.with(alpha: (current ? 0.9 : 0.4) * opacity),
                    strokeWidth: 1, glow: current ? glow : 0
                ))
            }
        }
    }

    /// Whether the district at `frame` is wide enough on screen for its modules to show, as blocks or as tiles.
    func showsBlocks(in frame: CGRect, sight: Sight) -> Bool { frame.width * sight.scale(of: frame) > 50 }

    // MARK: Layout

    /// Packs each host's pipelines into districts, and the hosts into the mesh, when what's there or its sizes change.
    /// Districts and hosts that move ease to their new places, and pipelines' tiles with them.
    func layOut() {
        if listWatch.isStale {
            let hosts = listWatch.read { continuum.hosts.map { ($0, $0.pipelines) } }
            listed = hosts.map { host, pipelines in (host, pipelines.map { ($0, stage(for: $0)) }) }
            needsPacking = true
        }
        for (_, pipelines) in listed { for (_, stage) in pipelines where stage.prepare(at: time) { needsPacking = true } }
        // Its signature is emptied when a stage or the theme is new.
        guard needsPacking || signature.isEmpty else { return }
        needsPacking = false
        pack()
    }

    /// Packs them as they're listed and sized now.
    private func pack() {
        let look = theme.continuum
        var hostSizes: [(host: MeepHost, size: CGSize, districts: [(MeepPipeline, CGRect)])] = []
        // Told apart from how they were last packed by what decides it, so the view isn't moved for nothing.
        var key = "\(look.hostGap),\(look.districtGap)"
        for (host, pipelines) in listed {
            var sizes: [(MeepPipeline, CGSize)] = []
            for (pipeline, stage) in pipelines {
                let content = stage.layoutBounds.isEmpty ? CGSize(width: 260, height: 120) : stage.layoutBounds.size
                let size = CGSize(width: max(content.width + look.districtPadding * 2, 320),
                                  height: content.height + look.districtPadding * 2 + look.districtHeader)
                sizes.append((pipeline, size))
                key += "|\(pipeline.id):\(Int(size.width))x\(Int(size.height))"
            }
            // Districts packed by size, tallest first, so rows waste little room.
            let order = sizes.indices.sorted { sizes[$0].1.height != sizes[$1].1.height ? sizes[$0].1.height > sizes[$1].1.height : sizes[$0].0.name < sizes[$1].0.name }
            let (places, packed) = Self.shelfPack(order.map { sizes[$0].1 }, gap: look.districtGap, aspect: 1.7)
            let districts = zip(order, places).map { index, place in (sizes[index].0, CGRect(origin: place, size: sizes[index].1)) }
            let content = packed.width > 0 ? packed : CGSize(width: 520, height: 160)
            let size = CGSize(width: max(content.width + look.hostPadding * 2, 760), height: content.height + look.hostPadding + look.hostHeader)
            hostSizes.append((host, size, districts))
            key += "#\(host.name):\(pipelines.count)"
        }
        key += "~" + edges.map { "\($0.a)>\($0.b):\($0.weight)" }.joined(separator: ",")
        guard key != signature else { return }
        let first = signature.isEmpty && hostPlaces.isEmpty
        signature = key
        defer {
            // What the view shows whole stays whole as the layout changes, eased, until the person moves the view.
            if followsLayout, fitted, viewSize.width > 0, focus?.module == nil {
                if let target = target(for: focus) { cameraEasing = Easing(from: camera, to: target, start: time) }
            }
        }

        // The mesh: a damped force layout (design, section 7), from where each host was.
        let centres = ForceLayout(gap: look.hostGap, aspect: 1.8).layOut(
            hostSizes.map { entry in
                ForceLayout.Node(id: entry.host.name, size: entry.size, position: hostPlaces[entry.host.name].map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) })
            },
            edges: edges
        )
        let hostOrigins = hostSizes.map { entry in
            let centre = centres[entry.host.name] ?? .zero
            return CGPoint(x: centre.x - entry.size.width / 2, y: centre.y - entry.size.height / 2)
        }
        var newHosts: [String: Placed] = [:]
        var newDistricts: [String: Placed] = [:]
        var all = CGRect.null
        for ((host, size, districts), origin) in zip(hostSizes, hostOrigins) {
            let frame = CGRect(origin: origin, size: size)
            all = all.union(frame)
            newHosts[host.name] = place(frame, was: hostPlaces[host.name], first: first)
            for (pipeline, local) in districts {
                let district = local.offsetBy(dx: origin.x + look.hostPadding, dy: origin.y + look.hostHeader)
                let placedBefore = districtPlaces[pipeline.id] != nil
                newDistricts[pipeline.id] = place(district, was: districtPlaces[pipeline.id], first: first)
                stage(for: pipeline).place(
                    at: CGPoint(x: district.minX + look.districtPadding, y: district.minY + look.districtTop),
                    animated: placedBefore && !first
                )
            }
        }
        hostPlaces = newHosts
        districtPlaces = newDistricts
        // Room above for the top row's headers, which sit over their plates.
        meshBounds = all.isNull ? .zero : CGRect(x: all.minX, y: all.minY - 320, width: all.width, height: all.height + 320)
        everything = meshBounds
        boundarySignature = ""
        let shown = Set(newDistricts.keys)
        stages = stages.filter { shown.contains($0.key) }
    }

    func place(_ frame: CGRect, was: Placed?, first: Bool) -> Placed {
        guard let was, !first, was.frame != frame else { return was.map { Placed(frame: frame, from: $0.from, start: $0.start) } ?? Placed(frame: frame, from: nil, start: time) }
        return Placed(frame: frame, from: was.at(time), start: time)
    }

    /// Places boxes in rows, left to right, wrapping at a width that makes the whole about `aspect` times as wide as
    /// it's tall. Returns each box's top left and the size of the whole.
    public static func shelfPack(_ sizes: [CGSize], gap: CGFloat, aspect: CGFloat) -> ([CGPoint], CGSize) {
        guard !sizes.isEmpty else { return ([], .zero) }
        let area = sizes.reduce(0) { $0 + ($1.width + gap) * ($1.height + gap) }
        let widest = sizes.map(\.width).max() ?? 0
        let target = max(widest, (area * aspect).squareRoot())
        var places: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        var width: CGFloat = 0
        for size in sizes {
            if x > 0, x + size.width > target {
                x = 0
                y += row + gap
                row = 0
            }
            places.append(CGPoint(x: x, y: y))
            width = max(width, x + size.width)
            x += size.width + gap
            row = max(row, size.height)
        }
        return (places, CGSize(width: width, height: y + row))
    }

    /// Where a host or pipeline is drawn, in world units.
    public func frame(of address: MeepAddress) -> CGRect? {
        if let pipeline = address.pipeline {
            return districtPlaces["\(address.host)/\(pipeline)"]?.at(time)
        }
        return hostPlaces[address.host]?.at(time)
    }

    // MARK: Camera

    /// Where the camera is going, or is, looking the way it will there.
    private var destination: Camera { settled(cameraEasing?.to ?? camera) }
    public var settledCamera: Camera { destination }

    /// `camera` tilted and turned as the view is now, and as it will be once it has eased to its attitude.
    private func looking(_ camera: Camera) -> Camera { attitudeEasing.applied(to: camera, at: time, look: theme.city.tilt) }
    private func settled(_ camera: Camera) -> Camera { attitudeEasing.settled(camera, look: theme.city.tilt) }

    public var attitude: ViewAttitude { attitudeEasing.attitude }

    /// The camera now, for tests and overlays.
    public var currentCamera: Camera { camera }
    public var currentViewSize: CGSize { viewSize }

    /// The least zoom: enough to see the whole mesh with room round it.
    private var minimumScale: CGFloat {
        let all = fitting(everything, cap: 1)
        return min(Camera.minimumScale, all.scale * 0.5)
    }

    func fitting(_ rect: CGRect, cap: CGFloat = 1.5, margin: CGFloat = 40) -> Camera {
        guard viewSize.width > margin * 2, viewSize.height > margin * 2 else {
            return destination.moved(to: CGPoint(x: rect.midX, y: rect.midY), scale: camera.scale)
        }
        return destination.fitting(rect, in: viewSize, margin: margin, closest: cap, furthest: 0.002, otherwise: camera.scale, looking: settled)
    }

    func ease(to target: Camera) {
        cameraEasing = Easing(from: camera, to: target, start: time)
    }

    /// Eases the view to show something: a module close enough to read, a pipeline whole, a host with its pipelines,
    /// or the whole mesh for nil. The view's focus becomes it at once.
    public func show(_ address: MeepAddress?, animated: Bool = true) {
        guard viewSize.width > 0 else {
            pendingShow = .some(address)
            pendingBoundary = false
            return
        }
        layOut()
        movedAt = nil
        followsLayout = address?.module == nil
        var target: Camera?
        if let address, let pipelineName = address.pipeline, let pipeline = continuum.pipeline(at: address) {
            let district = districtPlaces[pipeline.id]?.frame
            if let key = address.module ?? nil, let stage = stages[pipeline.id] {
                stage.share(camera, viewSize: viewSize)
                if let module = pipeline.module(key) ?? pipeline.modules.first(where: { $0.name == key || $0.label == key }) {
                    _ = stage.show(module.key)
                }
                target = cameraEasing?.to
            } else if let district {
                target = fitting(district)
            }
            setFocus(MeepAddress(host: address.host, pipeline: pipelineName))
        } else if let address, let frame = hostPlaces[address.host]?.frame {
            target = fitting(CGRect(x: frame.minX, y: frame.minY - 200, width: frame.width, height: frame.height + 200), cap: 0.8)
            setFocus(MeepAddress(host: address.host))
        } else {
            // The mesh: its hosts whole, as plates; the boundary round them is further out.
            level = .mesh
            setFocus(nil)
            target = fitting(meshBounds.isEmpty ? everything : meshBounds, cap: 0.5)
        }
        guard let target else { return }
        if animated {
            ease(to: target)
        } else {
            cameraEasing = nil
            camera = target
        }
    }

    /// The camera that shows a pipeline, a host or the whole mesh whole.
    private func target(for address: MeepAddress?) -> Camera? {
        if let address, address.pipeline != nil {
            return districtPlaces["\(address.host)/\(address.pipeline!)"].map { fitting($0.frame) }
        }
        if let address {
            return hostPlaces[address.host].map { fitting(CGRect(x: $0.frame.minX, y: $0.frame.minY - 200, width: $0.frame.width, height: $0.frame.height + 200), cap: 0.8) }
        }
        if level == .boundary { return boundaryTarget() }
        let mesh = meshBounds.isEmpty ? everything : meshBounds
        return mesh.isEmpty ? nil : fitting(mesh, cap: 0.5)
    }

    /// Shows the whole of what the view is about: a pipeline, a host, the mesh, or the boundary round it, eased.
    public func fit() {
        if focus == nil, level == .boundary { showBoundary() } else { show(focus) }
    }

    /// Scrolling moves the view, as content dragged by `offset` view points, with the pointer now at `point`, or the middle.
    public func pan(by offset: CGVector, to point: CGPoint? = nil) {
        cameraEasing = nil
        followsLayout = false
        camera = camera.panned(by: offset, to: point ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), in: viewSize)
        movedAt = time
    }

    /// Pinching zooms around the pointer. Going on past the closest zoom over a tile opens its text beside the canvas
    /// (design, section 2).
    public func zoom(by factor: CGFloat, at point: CGPoint) {
        cameraEasing = nil
        followsLayout = false
        if factor > 1, camera.scale >= Camera.maximumScale * 0.999 {
            pastClosest *= factor
            if pastClosest > 1.6, case .inside(let address, .tile(let key))? = hit(at: point), let pipeline = continuum.pipeline(at: address) {
                pastClosest = 1
                stage(for: pipeline).requestText(at: key)
            }
        } else if factor < 1 {
            pastClosest = 1
        }
        camera = camera.zoomed(by: factor, at: point, in: viewSize, minimum: minimumScale, looking: looking)
        movedAt = time
    }

    /// Turning goes round the pointer.
    public func turn(by angle: CGFloat, at point: CGPoint) {
        cameraEasing = nil
        followsLayout = false
        attitudeEasing.turn(by: angle)
        camera = camera.turned(by: angle, at: point, in: viewSize)
        movedAt = time
    }

    /// Tilts and turns the view about its middle, staying as close. What it shows whole stays whole, though, until the
    /// person moves the view, so it goes a little further off to tilt.
    public func take(_ attitude: ViewAttitude, animated: Bool) {
        guard attitude != self.attitude else { return }
        attitudeEasing.take(attitude, from: camera, at: time, look: theme.city.tilt, animated: animated)
        if followsLayout, fitted, viewSize.width > 0, focus?.module == nil, let target = target(for: focus) {
            if animated { ease(to: target) } else { (cameraEasing, camera) = (nil, target) }
        }
        camera = looking(camera)
    }

    /// Zooms in or out a step around the middle, eased. Zooming in at the closest zoom opens the selected module's text.
    public func step(zoomingIn: Bool) {
        let from = destination
        if zoomingIn, from.scale >= Camera.maximumScale * 0.999, let stage = focusedStage, let key = stage.tileKeys.first(where: stage.selection.contains) {
            stage.requestText(at: key)
            return
        }
        ease(to: from.zoomed(by: zoomingIn ? 1.5 : 1 / 1.5, at: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), in: viewSize, minimum: minimumScale))
        followsLayout = false
        movedAt = time + 0.9
    }

    // MARK: Focus

    /// Once the person has stopped moving the view, settles on what it's about: the pipeline filling it, the host
    /// filling it, or the mesh. Thresholds are lower for what it's already about, so it doesn't flicker.
    private func settleIfStill() {
        guard let movedAt, time - movedAt > 0.35, cameraEasing == nil else { return }
        self.movedAt = nil
        let settled = focusNow()
        if settled != focus {
            setFocus(settled)
            onFocus?(settled)
        }
    }

    func setFocus(_ address: MeepAddress?) {
        if focus != address { focus = address }
        let level: ZoomLevel = address?.pipeline != nil ? .pipeline : address != nil ? .host : self.level == .boundary && plateness < 0.6 ? .boundary : .mesh
        if self.level != level { self.level = level }
    }

    /// What the view is about now, from what fills it.
    func focusNow() -> MeepAddress? {
        let scale = camera.scale
        let center = camera.center
        // How much of the view something fills, the way it fills most.
        func share(_ frame: CGRect) -> CGFloat {
            let shown = camera.viewRect(frame, in: viewSize)
            return max(shown.width / viewSize.width, shown.height / max(viewSize.height, 1))
        }
        if scale >= theme.continuum.tilesFrom * 2 {
            for host in continuum.hosts {
                for pipeline in host.pipelines {
                    guard let frame = districtPlaces[pipeline.id]?.frame, frame.insetBy(dx: -40, dy: -40).contains(center) else { continue }
                    if share(frame) >= (focus == pipeline.address ? 0.3 : 0.45) { return pipeline.address }
                }
            }
        }
        for host in continuum.hosts {
            guard let frame = hostPlaces[host.name]?.frame, frame.contains(center) else { continue }
            if share(frame) >= (focus?.host == host.name ? 0.3 : 0.45) { return host.address }
        }
        return nil
    }

    // MARK: Pointer

    /// What's at `point`, in view points: an endpoint on the boundary; a pipeline's tile or wire when it's drawn in
    /// full; a flow; else a pipeline's plate, else a host.
    public func hit(at point: CGPoint) -> ContinuumHit? {
        hit(along: camera.ray(through: point, in: viewSize))
    }

    /// The same along a line of sight. Tilted, a tile that stands in front of something further off is met first.
    public func hit(along ray: StageRay) -> ContinuumHit? {
        let sight = sight
        if let ground = ray.point(), let id = endpoint(at: ground, sight: sight) { return .endpoint(id) }
        if let inside = inside(along: ray, sight: sight) { return .inside(inside.pipeline.address, inside.hit) }
        if let id = flow(at: camera.viewPoint(along: ray, in: viewSize), sight: sight) { return .flow(id) }
        return plate(along: ray, sight: sight)
    }

    /// A tile or wire of a pipeline drawn in full that a line of sight meets, and the pipeline.
    private struct Inside {
        var pipeline: MeepPipeline
        var hit: StageHit
        var distance: Double
    }

    /// The nearest tile or wire along a line of sight, of all the pipelines it passes over low enough to meet one.
    private func inside(along ray: StageRay, sight: Sight) -> Inside? {
        guard plateness > 0.99, let low = ray.reach(upTo: Double(theme.city.tallest)) else { return nil }
        let passed = CGRect(around: [ray.ground(under: low.lowerBound), ray.ground(under: low.upperBound)])
        var nearest: Inside?
        for host in continuum.hosts.reversed() {
            for pipeline in host.pipelines.reversed() {
                guard let frame = districtPlaces[pipeline.id]?.at(time), frame.intersects(passed), showsTiles(in: frame, sight: sight) else { continue }
                let stage = stage(for: pipeline)
                stage.share(camera, viewSize: viewSize)
                guard let met = stage.meeting(ray), met.distance < nearest?.distance ?? .infinity,
                      isReachable(at: ray.ground(under: met.distance), sight: sight) else { continue }
                nearest = Inside(pipeline: pipeline, hit: met.hit, distance: met.distance)
            }
        }
        return nearest
    }

    /// The pipeline whose district a line of sight comes down on; if `reachable`, only where its tiles can be pointed at.
    private func district(along ray: StageRay, sight: Sight, reachable: Bool = false) -> MeepPipeline? {
        guard let ground = ray.point(), !reachable || isReachable(at: ground, sight: sight) else { return nil }
        for host in continuum.hosts.reversed() {
            if let pipeline = host.pipelines.last(where: { districtPlaces[$0.id]?.at(time).contains(ground) == true }) { return pipeline }
        }
        return nil
    }

    /// The pipeline's plate a line of sight comes down on, or the host's, or its node.
    private func plate(along ray: StageRay, sight: Sight) -> ContinuumHit? {
        guard let ground = ray.point() else { return nil }
        if plateness > 0.5 {
            if let pipeline = district(along: ray, sight: sight) { return .pipeline(pipeline.address) }
            return continuum.hosts.last { hostPlaces[$0.name]?.at(time).contains(ground) == true }.map { .host($0.name) }
        }
        return continuum.hosts.last { host in
            guard let node = hostPlaces[host.name]?.at(time), let scale = sight.scale(at: CGPoint(x: node.midX, y: node.midY)) else { return false }
            return hypot(ground.x - node.midX, ground.y - node.midY) <= (theme.continuum.nodeSize / 2 + 4) / scale
        }.map { .host($0.name) }
    }

    public func hover(at point: CGPoint?) {
        guard let point else {
            if hovered != nil { hovered = nil }
            for stage in stages.values { stage.hover(at: nil) }
            return
        }
        pointer = point
        let hit = hit(at: point)
        for (id, stage) in stages {
            if case .inside(let address, _)? = hit, "\(address.host)/\(address.pipeline ?? "")" == id {
                stage.hover(at: point)
            } else if stage.hovered != nil {
                stage.hover(at: nil)
            }
        }
        if hit != hovered { hovered = hit }
    }

    /// A click: inside a pipeline drawn in full, as on its own canvas; on a plate, selects it.
    public func click(at point: CGPoint, modifiers: StageModifiers = []) {
        let hit = hit(at: point)
        if let stage = pipelineStage(at: point), case .inside? = hit {
            stage.click(at: point, modifiers: modifiers)
            return
        }
        if let stage = pipelineStage(at: point), stage.tracer(at: point) != nil {
            stage.click(at: point, modifiers: modifiers)
            return
        }
        for stage in stages.values where !stage.selection.isEmpty && !modifiers.contains(.command) { stage.select([], reveal: false) }
        switch hit {
        case .host(let name)?: onSelect?(MeepAddress(host: name))
        case .pipeline(let address)?: onSelect?(address)
        default: break
        }
    }

    /// A double click: opens a tile's text; zooms into a pipeline or host; or shows the whole mesh.
    public func doubleClick(at point: CGPoint) {
        switch hit(at: point) {
        case .inside(let address, .tile(let key))?:
            if let pipeline = continuum.pipeline(at: address) { stage(for: pipeline).requestText(at: key) }
        case .inside(let address, .wire)?, .pipeline(let address)?:
            show(address)
            onFocus?(address)
        case .host(let name)?:
            show(MeepAddress(host: name))
            onFocus?(MeepAddress(host: name))
        case .flow(let id)?:
            showFlow(id)
        case .endpoint(let id)?:
            showEndpoint(id)
        case nil:
            show(nil)
            onFocus?(nil)
        }
    }

    /// Hosts, pipelines, and the tiles and wires of those drawn in full, and the boundary's endpoints, for VoiceOver.
    public func accessibilityItems() -> [StageAccessibilityItem] {
        var items: [StageAccessibilityItem] = []
        let screen = CGRect(origin: .zero, size: viewSize), sight = sight
        for (id, frame) in endpointsOnScreen where frame.intersects(screen) {
            guard let endpoint = flowMap.boundary.first(where: { $0.id == id }) else { continue }
            items.append(StageAccessibilityItem(hit: .tile("endpoint:\(id)"), label: "Outside: \(endpoint.name), \(Self.ratesLine(endpoint))", frame: frame))
        }
        for host in continuum.hosts {
            guard let frame = hostPlaces[host.name]?.at(time) else { continue }
            let shown = camera.viewRect(frame, in: viewSize)
            guard shown.intersects(screen) else { continue }
            items.append(StageAccessibilityItem(hit: .tile("host:\(host.name)"), label: "Host \(host.title): \(HostSummary(host, in: group(of: host)).line)", frame: shown))
            for pipeline in host.pipelines {
                guard let district = districtPlaces[pipeline.id]?.at(time) else { continue }
                let rect = camera.viewRect(district, in: viewSize)
                guard rect.intersects(screen) else { continue }
                items.append(StageAccessibilityItem(hit: .tile("pipeline:\(pipeline.id)"), label: "Pipeline \(pipeline.name): \(PipelineSummaryLine(pipeline, current: host.isReachable && pipeline.state.isLive, standing: standing(of: pipeline)).line)", frame: rect))
                if sight.scale(of: district) >= theme.continuum.tilesFrom { items += stage(for: pipeline).accessibilityItems() }
            }
        }
        return items
    }
}

// MARK: As a visualisation

extension ContinuumStage: TileEditing {
    public var name: String { "Continuum" }
    public var title: String { "The Continuum: hosts and their pipelines" }

    /// The mesh, a host or a pipeline, or the module selected in it if it's the only one. It draws neither messages nor
    /// what they hold as things to be about, so those of the focus it was given are kept, while it's about the same thing.
    public var viewFocus: ViewFocus {
        var address = focus
        if let focus, let stage = focusedStage, stage.selection.count == 1, let key = stage.selection.first { address = focus.module(key) }
        if let givenFocus, givenFocus.address == address { return givenFocus }
        return ViewFocus(address)
    }

    public func show(_ focus: ViewFocus, animated: Bool) {
        givenFocus = focus
        show(focus.address, animated: animated)
    }

    public func activate() {
        isActive = true
    }

    public func deactivate() {
        isActive = false
        hover(at: nil)
        for pipeline in continuum.hosts.flatMap(\.pipelines) {
            pipeline.shownAs = .listed
            pipeline.flowsShownAs = .none
        }
    }

    public var pipelineStages: [PipelineStage] { Array(stages.values) }

    public func pressTile(at point: CGPoint) -> PressedTile? {
        guard case .inside(_, .tile(let key))? = hit(at: point), let stage = dropStage(at: point) else { return nil }
        return PressedTile(key: key, stage: stage)
    }
}

// MARK: Roll-ups in words

/// A host's roll-up as one line: its pipelines, its place in its group, rate, cores and connection.
public struct HostSummary {
    public let line: String
    public let short: String

    @MainActor public init(_ host: MeepHost, in group: DaemonGroup?) {
        guard host.isReachable else {
            if case .refused = host.status {
                // Said where it shows: the daemon answered, but turned Synesthesia's credential away.
                line = "refused Synesthesia's credential; as last seen"
                short = "refused"
            } else {
                line = "can't be reached; as last seen"
                short = "unreachable"
            }
            return
        }
        var parts = ["\(host.pipelines.count) pipeline\(host.pipelines.count == 1 ? "" : "s")"]
        if let place = host.place(in: group) { parts.append(place) }
        parts.append("\(StageFormat.rate(host.intake)) in")
        if let headroom = host.headroom {
            parts.append("\(Self.cores(headroom.daemon ?? headroom.pipelines)) of \(headroom.cores) cores")
        } else if host.load > 0 {
            parts.append("\(Self.cores(host.load)) cores busy")
        }
        if let budget = host.budget, host.traffic.subscribed {
            parts.append("\(StageFormat.bytes(host.traffic.bandwidth))/s of \(StageFormat.bytes(budget))/s")
        }
        line = parts.joined(separator: "  ·  ")
        short = (group?.leader?.host == host.name ? "leads  ·  " : "") + "\(StageFormat.rate(host.intake)) in" + (host.headroom.map { "  ·  \(Int(((1 - $0.spare) * 100).rounded()))% busy" } ?? "")
    }

    static func cores(_ value: Double) -> String {
        value < 0.1 ? String(format: "%.2f", value) : String(format: "%.1f", value)
    }
}

/// A pipeline's roll-up as one line: what comes in, how busy it is, errors and handling time, and where its group's other
/// copies of it are.
public struct PipelineSummaryLine {
    public let line: String

    @MainActor public init(_ pipeline: MeepPipeline, current: Bool, standing: PipelineStanding?) {
        guard current else {
            line = pipeline.state.isLive ? "as last seen"
                : pipeline.state == .standby ? standing?.short ?? "on standby: another member of its group runs it" : pipeline.state.rawValue
            return
        }
        var parts = ["\(StageFormat.rate(pipeline.intake)) in"]
        let busiest = pipeline.modules.map(\.load).max() ?? 0
        if busiest > 0.005 { parts.append("busiest \(Int((busiest * 100).rounded()))%") }
        if pipeline.errorRate > 0.05 { parts.append("\(StageFormat.rate(pipeline.errorRate)) failing") }
        if pipeline.queued > 0 { parts.append("\(StageFormat.count(pipeline.queued)) queued") }
        if let median = pipeline.timing.quantile(0.5) { parts.append("p50 \(StageFormat.duration(median))") }
        if let standing { parts.append(standing.short) }
        line = parts.joined(separator: "  ·  ")
    }
}
