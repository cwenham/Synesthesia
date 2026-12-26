import CoreGraphics
import MeepClient

/// What the drawing says about a pipeline's shape, beside it: why something has gone brown, and how to put it right.
public struct DesignAdvice: Identifiable, Sendable, Equatable {
    public var id: String
    /// The key of the module it's about.
    public var module: String
    public var text: String
    /// The colour of what it's about, to match it to the drawing by.
    public var color: StageColor
}

/// What a pipeline's graph says of its shape, read once for each graph: its Taps' groups, and what crosses its edge.
struct PipelineReading {
    private(set) var graph: PipelineGraph?
    private(set) var groups: [TapGroup] = []
    /// By module.
    private(set) var crossings: [String: EdgeCrossing] = [:]
    /// Modules with something under or after them.
    private(set) var feeding: Set<String> = []
    private var groupOfLink: [String: Int] = [:]
    private var groupOfTap: [String: Int] = [:]

    /// Reads `graph`, unless it's the one read last.
    mutating func read(_ graph: PipelineGraph?) {
        guard graph != self.graph else { return }
        self = PipelineReading()
        self.graph = graph
        guard let graph else { return }
        groups = graph.tapGroups
        crossings = Dictionary(graph.edgeCrossings.map { ($0.module, $0) }, uniquingKeysWith: { first, _ in first })
        feeding = Set(graph.links.map(\.from))
        for (index, group) in groups.enumerated() {
            for link in group.links { groupOfLink[link] = index }
            for tap in group.taps where groupOfTap[tap] == nil { groupOfTap[tap] = index }
        }
    }

    /// The Taps a link's one of, if it goes to one.
    func taps(ofLink key: String) -> TapGroup? { groupOfLink[key].map { groups[$0] } }
    /// The Taps a module's one of, if it is one.
    func taps(with key: String) -> TapGroup? { groupOfTap[key].map { groups[$0] } }
}

/// An arrow at a pipeline's edge as it's laid out, into an inlet or out of an outlet, with the types it carries. Its points
/// are from where it meets its tile, so it moves with it.
struct PlacedCrossing {
    let label: String
    let labelWidth: CGFloat
    let isInward: Bool
    private let arrow: [CGPoint]
    /// The arrow's end away from the tile, which its label's beside.
    private let far: CGPoint
    private let gap: CGFloat
    private let drop: CGFloat

    /// Its node's id in the layout, when its label has a place of its own there; unlike any module's key.
    static func node(for key: String) -> String { "\(key).edge" }

    /// A short arrow beside its tile, its label past it.
    init(_ label: String, width: CGFloat, isInward: Bool, look: EdgeLook) {
        let far = CGPoint(x: isInward ? -look.arrowLength : look.arrowLength, y: 0)
        self.init(label, width: width, isInward: isInward, look: look, far: far, path: isInward ? [far, .zero] : [.zero, far])
    }

    /// An arrow that runs to `far`, where the layout found room for its label. Going out, it stays level to `bend`, clear
    /// of the labels in its own column, before it turns.
    init(_ label: String, width: CGFloat, isInward: Bool, look: EdgeLook, to far: CGPoint, bend: CGFloat) {
        let path = isInward ? WireRouter.route(from: far, to: .zero, through: [])
            : WireRouter.route(from: .zero, to: far, through: [CGPoint(x: bend, y: 0)])
        self.init(label, width: width, isInward: isInward, look: look, far: far, path: path)
    }

    private init(_ label: String, width: CGFloat, isInward: Bool, look: EdgeLook, far: CGPoint, path: [CGPoint]) {
        self.label = label
        labelWidth = width
        self.isInward = isInward
        let tip = path.last!
        let head = look.arrowHead
        arrow = path + [CGPoint(x: tip.x - head, y: tip.y - head), tip, CGPoint(x: tip.x - head, y: tip.y + head)]
        self.far = far
        (gap, drop) = (look.labelGap, look.labelDrop)
    }

    /// Where it meets a tile: just off the middle of its left side, coming in, or its right, going out.
    func edge(of face: CGRect, shape: TileShape) -> CGPoint {
        let x = isInward ? shape.leftEdge(atY: 0, size: face.size) - 2 : shape.rightEdge(atY: 0, size: face.size) + 2
        return CGPoint(x: face.midX + x, y: face.midY)
    }

    func arrow(id: String, from edge: CGPoint, color: StageColor) -> StageWire {
        StageWire(id: id, kind: .main, points: arrow.map { CGPoint(x: $0.x + edge.x, y: $0.y + edge.y) }, color: color)
    }

    /// The point its label is of, and where the label starts: past the arrow's end, on the side that's away from it in a view
    /// that's turned by `heading`.
    func labelPlace(from edge: CGPoint, heading: CGFloat) -> (anchor: CGPoint, origin: CGPoint) {
        let anchor = CGPoint(x: far.x + edge.x, y: far.y + edge.y)
        let isOnLeft = isInward == (cos(heading) >= 0)
        return (anchor, CGPoint(x: isOnLeft ? anchor.x - gap - labelWidth : anchor.x + gap, y: anchor.y + drop))
    }
}

extension EdgeLook {
    /// A funnel beside `edge`, the way messages leave: wide where they come from, narrow where they go on.
    func funnel(id: String, at edge: CGPoint, color: StageColor) -> StageWire {
        let left = edge.x + funnelGap
        let (wide, narrow) = (funnelSize * 0.5, funnelSize * 0.16)
        let neck = left + funnelSize * 0.6
        let points = [
            CGPoint(x: left, y: edge.y - wide), CGPoint(x: neck, y: edge.y - narrow), CGPoint(x: left + funnelSize, y: edge.y - narrow),
            CGPoint(x: left + funnelSize, y: edge.y + narrow), CGPoint(x: neck, y: edge.y + narrow), CGPoint(x: left, y: edge.y + wide),
            CGPoint(x: left, y: edge.y - wide),
        ]
        return StageWire(id: id, kind: .main, points: points, color: color)
    }
}
