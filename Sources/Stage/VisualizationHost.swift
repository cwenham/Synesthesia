import CoreGraphics
import Foundation
import Observation

/// The look a window draws its visualisation in.
public enum ViewStyle: String, CaseIterable, Sendable {
    /// Straight down on flat tiles, in the Metal renderer: the exact one to read a pipeline by.
    case flat
    /// A lit city that tilts and turns, in the RealityKit renderer.
    case city
}

/// What one window shows: the visualisations it can, the one it does, and the style it draws them in. Surfaces, menus and
/// tools ask it rather than any one visualisation, so another is added by registering it here.
///
/// The style is the window's, and which way it's turned is the visualisation's, so any visualisation is drawn in either
/// style, and changing one keeps the other.
@MainActor @Observable
public final class VisualizationHost {
    /// In the order they were registered.
    public private(set) var visualizations: [any Visualization]
    public private(set) var showing: any Visualization

    public var style = ViewStyle.flat {
        didSet { if style != oldValue { look(animated: true) } }
    }
    /// How the City view tilts.
    public var tilt = ViewTilt.withZoom {
        didSet { if tilt != oldValue { look(animated: true) } }
    }
    /// Whether the surface has the city's renderer drawing, which takes it a moment after the City view's asked for. Until it
    /// does, the view stays as a map, since the Flat view's renderer can't draw a tilted one.
    public var canDrawCity = false {
        didSet { if canDrawCity != oldValue { look(animated: true) } }
    }
    /// Why there's no City view here, if it can't be drawn.
    public var cityProblem: String?
    /// Whether the system asks for less motion; the view then tilts and turns at once.
    @ObservationIgnored public var reducesMotion = false

    /// `first` shows from the start.
    public init(_ first: any Visualization) {
        visualizations = [first]
        showing = first
        first.activate()
        look(animated: false)
    }

    public func register(_ visualization: any Visualization) {
        guard !visualizations.contains(where: { $0 === visualization }) else { return }
        visualizations.append(visualization)
        if visualization !== showing { visualization.deactivate() }
    }

    /// Shows another visualisation, about the same thing as the one it takes the place of.
    public func show(_ visualization: any Visualization) {
        guard visualization !== showing else { return }
        register(visualization)
        let last = showing
        visualization.activate()
        visualization.show(last.viewFocus, animated: false)
        showing = visualization
        last.deactivate()
        look(animated: false)
    }

    /// Whether it needs the city's renderer: in the City view, and until its tilt has eased away after it.
    public var drawsCity: Bool { canDrawCity && (style == .city || !showing.currentCamera.isFlat) }

    /// Turns the view so that up the page is at the top again.
    public func faceUp() {
        var attitude = showing.attitude
        attitude.heading = 0
        showing.take(attitude, animated: !reducesMotion)
    }

    /// Turns the view a step clockwise, or the other way, about its middle.
    public func turn(clockwise: Bool) {
        var attitude = showing.attitude
        attitude.heading += clockwise ? .pi / 4 : -.pi / 4
        showing.take(attitude, animated: !reducesMotion)
    }

    private func look(animated: Bool) {
        let isCity = style == .city && canDrawCity
        showing.take(isCity ? ViewAttitude(tilt: tilt, heading: showing.attitude.heading) : .map, animated: animated && !reducesMotion)
    }
}
