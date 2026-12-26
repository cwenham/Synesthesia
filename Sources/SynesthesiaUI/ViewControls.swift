import Stage
import SwiftUI

extension ViewStyle {
    public var title: String {
        switch self {
        case .flat: "Flat"
        case .city: "City"
        }
    }

    var symbol: String {
        switch self {
        case .flat: "square.grid.2x2"
        case .city: "building.2"
        }
    }

    var help: String {
        switch self {
        case .flat: "Flat view (⌘1): tiles as on a map, seen from straight above"
        case .city: "City view (⌘2): tiles stand as tall as their queues are long, and the view tilts and turns"
        }
    }
}

extension View {
    /// The look of the small controls in the canvas's corners.
    func canvasControlStyle() -> some View {
        buttonStyle(.borderless)
            .padding(6)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.12)))
            .environment(\.colorScheme, .dark)
    }
}

/// Flat or City, with the one the window's in lit.
struct StyleButtons: View {
    let views: VisualizationHost

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ViewStyle.allCases, id: \.self) { style in
                Button { views.style = style } label: {
                    Image(systemName: style.symbol).foregroundStyle(views.style == style ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                }
                .help(style.help)
                .accessibilityLabel("\(style.title) View")
                .accessibilityAddTraits(views.style == style ? .isSelected : [])
            }
        }
        .canvasControlStyle()
    }
}

/// How far the City view tilts, to choose from: with the zoom, or one held whatever the zoom.
public struct TiltPicker: View {
    @Bindable var views: VisualizationHost

    public init(views: VisualizationHost) {
        self.views = views
    }

    public var body: some View {
        Picker("Tilt", selection: $views.tilt) {
            Text("With the Zoom").tag(ViewTilt.withZoom)
            Divider()
            Text("From Above").tag(ViewTilt.fromAbove)
            Text("Tilted").tag(ViewTilt.tilted)
            Text("Low").tag(ViewTilt.low)
        }
    }
}

/// The City view's tilt, and a compass to turn it by.
struct AttitudeButtons: View {
    let views: VisualizationHost

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                TiltPicker(views: views).pickerStyle(.inline).labelsHidden()
            } label: {
                Image(systemName: "angle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("How far the view tilts: more the closer you zoom, or held where you choose")
            .accessibilityLabel("Tilt")
            Compass(views: views)
        }
        .canvasControlStyle()
    }
}

/// Points up the page, whichever way the view is turned. Dragging it round turns the view, for a mouse with no way to turn
/// two fingers, and clicking it faces up again.
struct Compass: View {
    let views: VisualizationHost
    /// Which way the pointer was from the middle of it, while it's dragged.
    @State private var grip: Angle?

    private static let size: CGFloat = 16

    var body: some View {
        let heading = views.showing.attitude.heading
        Image(systemName: "location.north.circle.fill")
            .resizable()
            .frame(width: Self.size, height: Self.size)
            .foregroundStyle(heading == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
            .rotationEffect(.radians(-heading))
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { drag in
                        let angle = Angle(radians: atan2(drag.location.y - Self.size / 2, drag.location.x - Self.size / 2))
                        if let grip {
                            let view = views.showing.currentViewSize
                            views.showing.turn(
                                by: (grip - angle).radians.remainder(dividingBy: 2 * .pi), at: CGPoint(x: view.width / 2, y: view.height / 2)
                            )
                        }
                        grip = angle
                    }
                    .onEnded { _ in grip = nil }
            )
            .onTapGesture { views.faceUp() }
            .help("Points up the page. Drag it round to turn the view, or turn two fingers on the trackpad; click it to face up the page again.")
            .accessibilityElement()
            .accessibilityLabel("Compass")
            .accessibilityValue(heading == 0 ? "Facing up the page" : "Turned \(Int((heading * 180 / .pi).rounded()))°")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { views.faceUp() }
            .accessibilityAdjustableAction { views.turn(clockwise: $0 == .increment) }
    }
}
