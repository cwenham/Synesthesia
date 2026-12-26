import ContinuumKit
import CoreGraphics
import Foundation

/// What a view is about, in terms every visualisation shares, so that switching from one to another stays with the same
/// thing: a host, a pipeline or a module; a real message there; and a place in what the message holds. "Everything has a
/// focus" (design, section 2).
public struct ViewFocus: Hashable, Sendable {
    /// Nil for the whole mesh.
    public var address: MeepAddress?
    public var message: Message?
    /// Where in the message's contents: the names of fields and positions in lists, from the outside in.
    public var path: [String]

    /// A real message, as a probe saw it.
    public struct Message: Hashable, Sendable {
        public var probe: UUID
        public var id: String

        public init(probe: UUID, id: String) {
            self.probe = probe
            self.id = id
        }
    }

    public init(_ address: MeepAddress? = nil, message: Message? = nil, path: [String] = []) {
        self.address = address
        self.message = message
        self.path = path
    }
}

/// A way of seeing what's running: it turns the model into a ``StageSnapshot`` each frame, and takes the pointer's
/// gestures. ``ContinuumStage`` is the first. Each has its own camera, layout and level of detail.
///
/// Which renderer draws it is no concern of its own, and the views that draw it and the tools that describe it know it
/// only by this. What only some can do is in a protocol of its own, such as ``TileEditing``, asked for with `as?`.
@MainActor
public protocol Visualization: AnyObject {
    /// What it's called, among those there are to choose from.
    var name: String { get }
    /// What it shows, in words, for VoiceOver.
    var title: String { get }

    /// What it's about now, to hand to the visualisation that takes its place.
    var viewFocus: ViewFocus { get }
    /// Moves to what `focus` is about, or as near to it as it can show.
    func show(_ focus: ViewFocus, animated: Bool)

    /// Whether it's showing, and so asks the hosts for what it draws.
    var isActive: Bool { get }
    /// It's about to show: from now on it asks the hosts for what it draws.
    func activate()
    /// It no longer shows: it asks the hosts for nothing.
    func deactivate()

    /// Everything to draw at `time`, in seconds on a steady clock, in a view of `size` points.
    func frame(at time: Double, viewSize size: CGSize) -> StageSnapshot
    var currentCamera: Camera { get }
    /// Where the camera's on its way to, or is.
    var settledCamera: Camera { get }
    /// How it's tilted and turned, or is on its way to be.
    var attitude: ViewAttitude { get }
    /// Tilts and turns the view about its middle, eased if it's `animated`.
    func take(_ attitude: ViewAttitude, animated: Bool)
    /// The size of the view it was last drawn in, in points.
    var currentViewSize: CGSize { get }

    // Gestures, in view points.

    /// The pointer is at `point`, or has gone.
    func hover(at point: CGPoint?)
    func click(at point: CGPoint, modifiers: StageModifiers)
    func doubleClick(at point: CGPoint)
    /// The view's content is dragged by `offset`, with the pointer now at `point`, or the middle of the view for nil.
    func pan(by offset: CGVector, to point: CGPoint?)
    func zoom(by factor: CGFloat, at point: CGPoint)
    /// Turns the view about `point`, clockwise as on a compass, in radians.
    func turn(by angle: CGFloat, at point: CGPoint)
    /// Zooms a step around the middle, eased.
    func step(zoomingIn: Bool)
    /// Shows the whole of what it's about, eased.
    func fit()

    /// What's on screen, for VoiceOver.
    func accessibilityItems() -> [StageAccessibilityItem]
}

/// A visualisation that draws pipelines' tiles, which can be moved, dropped on and changed where they're drawn.
@MainActor
public protocol TileEditing: Visualization {
    /// The stage of the pipeline it's about, if it's about one: what keys, menus and ⌘Z act on.
    var focusedStage: PipelineStage? { get }
    /// The stage of the pipeline drawn in full under `point`, in view points, if its tiles are showing.
    func pipelineStage(at point: CGPoint) -> PipelineStage?
    /// The tile a press at `point` takes hold of, if it's one that can be moved.
    func pressTile(at point: CGPoint) -> PressedTile?
    /// Every pipeline's stage it has made, on screen or not.
    var pipelineStages: [PipelineStage] { get }
}

/// A tile held by the pointer. Dragging it carries its ghost, and lights the tile it would go under.
@MainActor
public struct PressedTile {
    public let key: String
    public let stage: PipelineStage

    public init(key: String, stage: PipelineStage) {
        self.key = key
        self.stage = stage
    }

    /// Carries it to `point`, in view points.
    public func drag(to point: CGPoint) {
        stage.dragTile(key, to: point)
    }

    /// Lets it go where it is: it moves, and everything under it, under the tile it's over, if it can go there.
    public func drop() {
        stage.editing?.move(key, under: stage.endTileDrag())
    }
}

extension TileEditing {
    /// The pipeline something dropped at `point` would go to: the one drawn in full there, if it can be edited.
    public func dropStage(at point: CGPoint) -> PipelineStage? {
        guard let stage = pipelineStage(at: point), stage.editing != nil else { return nil }
        return stage
    }

    /// Lights what something dropped at `point` would land on: a tile, or a wire. Returns whether it can be dropped there.
    public func lightDrop(at point: CGPoint) -> Bool {
        let under = dropStage(at: point)
        for stage in pipelineStages where stage !== under { stage.dropTarget = nil }
        guard let under else { return false }
        // While something is dragged over, what it would land on is lit, and nothing shows as hovered.
        hover(at: nil)
        under.dropTarget = under.hit(at: point)
        return true
    }

    /// Nothing is being dragged over any more.
    public func endDrop() {
        for stage in pipelineStages { stage.dropTarget = nil }
    }

    /// Drops `payload`, such as a verb or a message, at `point`. Returns whether it was taken.
    public func drop(_ payload: String, at point: CGPoint) -> Bool {
        endDrop()
        guard let stage = dropStage(at: point) else { return false }
        return stage.editing?.drop(payload, on: stage.hit(at: point)) ?? false
    }
}
