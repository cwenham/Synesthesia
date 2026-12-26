import CoreGraphics
import Foundation
import MeepClient
import Stage

/// How Claude asks for the canvas to be seen: which visualisation, in which view, tilted how far and turned which way. What
/// isn't asked for stays as it is.
@MainActor
struct AskedLook {
    private var visualization: (any Visualization)?
    private var style: ViewStyle?
    private var tilt: ViewTilt?
    /// In radians, as ``Camera/heading``.
    private var heading: CGFloat?

    /// Longest to wait for the City view's renderer, which takes a second or two to make the first time.
    private static let patience = Duration.seconds(10)

    /// `show`'s properties for it. A visualisation can be chosen once there's more than one.
    static func properties(of views: VisualizationHost) -> [String: JSONValue] {
        var properties: [String: JSONValue] = [
            "view": [
                "type": "string", "enum": .array(ViewStyle.allCases.map { .string($0.rawValue) }),
                "description": "flat is seen from straight above, and is the clearest for reading a pipeline; city stands each tile as tall as its queue, and can be tilted and turned.",
            ],
            "tilt": [
                "type": "string", "enum": .array(ViewTilt.choices.map { .string($0.asked) }),
                "description": "How far the City view tilts: more the closer it zooms, which is how it starts, or held from above, tilted (45°) or low (70°), where tall queues stand out most. Brings up the City view.",
            ],
            "heading": [
                "type": "number", "minimum": -360, "maximum": 360,
                "description": "Which way the City view faces, in degrees clockwise as on a compass: 0 is up the page, and at 90 what's on the right of the page is at the far side. Brings up the City view.",
            ],
        ]
        if views.visualizations.count > 1 {
            properties["visualization"] = [
                "type": "string", "enum": .array(views.visualizations.map { .string($0.name) }),
                "description": "What the canvas makes the focus. Another one shows the same thing its own way.",
            ]
        }
        return properties
    }

    init(_ arguments: JSONValue, for views: VisualizationHost) throws {
        visualization = try arguments["visualization"].map { asked in
            try Self.choice(asked, of: "visualization", among: views.visualizations, called: \.name)
        }
        style = try arguments["view"].map { try Self.choice($0, of: "view", among: ViewStyle.allCases, called: \.rawValue) }
        tilt = try arguments["tilt"].map { try Self.choice($0, of: "tilt", among: ViewTilt.choices, called: \.asked) }
        heading = try arguments["heading"].map { asked in
            guard let degrees = asked.number, degrees.isFinite else { throw ToolError("heading is a number of degrees, clockwise from up the page.") }
            return degrees * .pi / 180
        }
        guard tilt != nil || heading != nil else { return }
        guard style != .flat else { throw ToolError("The Flat view is always seen from straight above. Leave out tilt and heading, or ask for the city view.") }
        style = .city
    }

    private static func choice<Choice>(_ asked: JSONValue, of name: String, among choices: [Choice], called title: (Choice) -> String) throws -> Choice {
        if let choice = choices.first(where: { title($0).lowercased() == asked.string?.lowercased() }) { return choice }
        throw ToolError("\(name) can be \(choices.map(title).joined(separator: ", ")).")
    }

    var isEmpty: Bool { visualization == nil && style == nil }

    /// Changes the view, which eases there, and waits until it can be drawn that way.
    func take(in views: VisualizationHost) async throws {
        if let visualization { views.show(visualization) }
        guard let style else { return }
        views.cityProblem = nil
        views.style = style
        if let tilt { views.tilt = tilt }
        if let heading { views.face(heading) }
        let start = ContinuousClock.now
        while style == .city, !views.canDrawCity, ContinuousClock.now - start < Self.patience {
            if let problem = views.cityProblem { throw ToolError(problem) }
            // The person can go back to the Flat view meanwhile.
            guard views.style == .city else { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

extension ViewTilt {
    /// What Claude calls it: as the menu does.
    var asked: String { title.lowercased() }
}

extension ContinuumTools {
    /// How the canvas is seen: what it shows, in which view, and from where.
    static func describe(_ views: VisualizationHost) -> JSONValue {
        var result: [String: JSONValue] = ["visualization": .string(views.showing.name), "view": .string(views.style.rawValue)]
        if let problem = views.cityProblem { result["problem"] = .string(problem) }
        guard views.style == .city else { return .object(result) }
        guard views.canDrawCity else {
            result["note"] = "The City view isn't drawn yet, so the canvas is still flat. It's drawn once its window can be seen."
            return .object(result)
        }
        let camera = views.showing.settledCamera
        result["tilt"] = .string(views.tilt.asked)
        result["degreesFromAbove"] = .rounded(degrees(camera.pitch), places: 0)
        result["heading"] = .rounded(headingInDegrees(views), places: 0)
        result["heights"] = "A tile stands taller the longer its queue, with a line round it for each ten times as many messages waiting. When tilted, a tile's label leaves out lines that would run into the tile in front."
        return .object(result)
    }

    /// Clockwise from up the page, from 0 up to 360.
    static func headingInDegrees(_ views: VisualizationHost) -> Double {
        let heading = degrees(views.showing.attitude.heading).rounded()
        return heading < 0 ? heading + 360 : abs(heading)
    }

    private static func degrees(_ radians: CGFloat) -> Double { Double(radians) * 180 / .pi }
}
