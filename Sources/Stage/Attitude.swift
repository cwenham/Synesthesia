import CoreGraphics
import Foundation

/// How far a view tilts from looking straight down.
public enum ViewTilt: Hashable, Sendable {
    /// Flat far out and further over the closer it zooms, as the theme has it (``CityLook/Tilt-swift.struct``).
    case withZoom
    /// By as much whatever the zoom, in radians.
    case held(CGFloat)

    /// Straight down on a map, where nothing has a height.
    static let none = ViewTilt.held(0)
    /// Straight down on a city, but for a tilt too slight to see: what's tall still leans away from the middle of the view,
    /// and with none at all the pointer would look for it as if on a map (``Camera/isFlat``).
    public static let fromAbove = ViewTilt.held(slightest)
    private static let slightest: CGFloat = 0.1 * .pi / 180
    /// Enough to see how tall things stand and still read the ground.
    public static let tilted = ViewTilt.held(45 * .pi / 180)
    /// Low over the ground, where the tall stand out against what's behind them.
    public static let low = ViewTilt.held(70 * .pi / 180)

    /// The tilts to choose from, in menus and by Claude.
    public static let choices = [ViewTilt.withZoom, .fromAbove, .tilted, .low]

    /// What it's called where it's chosen.
    public var title: String {
        switch self {
        case .withZoom: "With the Zoom"
        case .fromAbove: "From Above"
        case .tilted: "Tilted"
        case .low: "Low"
        case .held(let pitch): "\(Int((pitch * 180 / .pi).rounded()))°"
        }
    }

    /// How far over it is at a zoom, in radians.
    func pitch(atScale scale: CGFloat, look: CityLook.Tilt) -> CGFloat {
        switch self {
        case .withZoom: max(look.pitch(atScale: scale), Self.slightest)
        case .held(let pitch): pitch
        }
    }
}

/// As text, to be kept between runs.
extension ViewTilt: RawRepresentable {
    public init?(rawValue: String) {
        if rawValue == "withZoom" {
            self = .withZoom
        } else if let pitch = Double(rawValue), (0...Camera.maximumPitch).contains(pitch) {
            self = .held(pitch)
        } else {
            return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .withZoom: "withZoom"
        case .held(let pitch): "\(Double(pitch))"
        }
    }
}

/// How a visualisation is looked at: how far its view is tilted, and which way it's turned.
public struct ViewAttitude: Hashable, Sendable {
    public var tilt: ViewTilt
    /// ``Camera/heading``: which way on the ground is up in the view, within half a turn either way of up the page.
    public var heading: CGFloat {
        didSet { heading = heading.remainder(dividingBy: 2 * .pi) }
    }

    public init(tilt: ViewTilt, heading: CGFloat = 0) {
        self.tilt = tilt
        self.heading = heading.remainder(dividingBy: 2 * .pi)
    }

    /// Straight down with up the page at the top: all that the Flat view can draw.
    public static let map = ViewAttitude(tilt: .none)

    /// `camera` looking this way from where it is, as far over as its zoom has it.
    func applied(to camera: Camera, look: CityLook.Tilt) -> Camera {
        var camera = camera
        camera.pitch = tilt.pitch(atScale: camera.scale, look: look)
        camera.heading = heading
        return camera
    }
}

/// A visualisation's attitude, and what's left of the way to it from the last one, which eases away. It's kept apart from
/// where the camera is and how close, which ease in their own time: the tilt can follow a zoom that's still changing.
struct AttitudeEasing {
    private(set) var attitude = ViewAttitude.map
    /// How much further over, and further round, it was when it was given its attitude.
    private var behind = (pitch: CGFloat(0), heading: CGFloat(0))
    private var way = Easing<CGFloat>(from: 1, to: 0, start: 0, duration: 0)

    /// Goes to `new` from how `camera` looks now, at once unless it's `animated`.
    mutating func take(_ new: ViewAttitude, from camera: Camera, at time: Double, look: CityLook.Tilt, animated: Bool) {
        attitude = new
        let goal = settled(camera, look: look)
        behind = animated ? (camera.pitch - goal.pitch, (camera.heading - goal.heading).remainder(dividingBy: 2 * .pi)) : (0, 0)
        way = Easing(from: 1, to: 0, start: time, duration: animated ? 0.9 : 0)
    }

    mutating func turn(by angle: CGFloat) { attitude.heading += angle }

    /// `camera` looking the way it will once it's there.
    func settled(_ camera: Camera, look: CityLook.Tilt) -> Camera { attitude.applied(to: camera, look: look) }

    /// `camera` looking the way it does at `time`.
    func applied(to camera: Camera, at time: Double, look: CityLook.Tilt) -> Camera {
        var camera = settled(camera, look: look)
        guard !way.isDone(at: time) else { return camera }
        let left = way.value(at: time)
        camera.pitch += behind.pitch * left
        camera.heading += behind.heading * left
        return camera
    }
}
