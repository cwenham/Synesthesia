import AppKit
import MetalKit
import MetalStage
import RealityStage
import Stage

/// Draws what a window shows, with the renderer its style needs: one face for each, the City's over the Flat's. Only the one
/// in front draws, but for the moment it takes them to change places.
final class CanvasFaces: NSView {
    private let host: VisualizationHost
    private let flat: CanvasFace
    private var city: CanvasFace?
    /// Whether the City's face is in front, or fading in.
    private var showsCity = false
    /// How many frames the City's renderer had drawn when its face was last started.
    private var cityStartedAt = 0
    private var isMakingCity = false
    /// How many times they've changed places, so a fade that's overtaken by another does nothing when it ends.
    private var changes = 0

    private static let fade = 0.25

    init(host: VisualizationHost, renderer: StageRenderer) {
        self.host = host
        flat = CanvasFace(device: renderer.device, pixelFormat: renderer.pixelFormat)
        super.init(frame: .zero)
        let background = Theme.current.canvas.background
        flat.clearColor = MTLClearColor(red: Double(background.x), green: Double(background.y), blue: Double(background.z), alpha: 1)
        flat.paint = { [weak self] face in
            guard let self else { return }
            chooseFace()
            guard !showsCity, let pass = face.currentRenderPassDescriptor, let drawable = face.currentDrawable,
                  let commands = renderer.makeCommandBuffer() else { return }
            renderer.encode(snapshot(), into: commands, pass: pass, size: bounds.size, pixelScale: pixelScale)
            commands.present(drawable)
            commands.commit()
        }
        flat.isPaused = false
        addSubview(flat)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        flat.frame = bounds
        city?.frame = bounds
    }

    /// Out of a window, nothing draws, so the City view starts again if it's put in another.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopCity() }
    }

    private var pixelScale: CGFloat { window?.backingScaleFactor ?? 2 }

    private func snapshot() -> StageSnapshot { host.showing.frame(at: CACurrentMediaTime(), viewSize: bounds.size) }

    /// Before each frame, puts the face in front that can draw it.
    private func chooseFace() {
        if host.style == .city, !host.canDrawCity {
            startCity()
        } else if !showsCity, !host.drawsCity, city?.isPaused == false {
            // The person went back before it was ready.
            stopCity()
        }
        bring(cityToFront: host.drawsCity)
    }

    /// Has the City's face draw, out of sight until there's something on it: until then, the view stays as it is.
    private func startCity() {
        guard let renderer = MacCanvas.city else { return makeCity() }
        let face = city ?? makeFace(for: renderer)
        if face.isPaused {
            cityStartedAt = renderer.framesDrawn
            face.isHidden = false
            face.isPaused = false
        } else if renderer.framesDrawn >= cityStartedAt + 2 {
            // What the first frame changes in RealityKit's scene shows in the next.
            host.canDrawCity = true
        }
    }

    private func makeCity() {
        guard !isMakingCity else { return }
        isMakingCity = true
        Task {
            defer { isMakingCity = false }
            do {
                _ = try await MacCanvas.makeCity()
            } catch {
                host.style = .flat
                host.cityProblem = "The City view can't be drawn on this Mac: \(error.localizedDescription)"
            }
        }
    }

    private func makeFace(for renderer: CityRenderer) -> CanvasFace {
        let face = CanvasFace(device: renderer.device, pixelFormat: CityRenderer.pixelFormat)
        // RealityKit writes to it in ways a view's own drawing doesn't.
        face.framebufferOnly = false
        face.alphaValue = 0
        face.isHidden = true
        face.paint = { [weak self] face in
            guard let self else { return }
            if showsCity { chooseFace() }
            // A frame that would only wait its turn is left out, rather than holding up everything else.
            guard !face.isPaused, renderer.isReady, let drawable = face.currentDrawable else { return }
            do {
                try renderer.draw(snapshot(), on: drawable, size: bounds.size, pixelScale: pixelScale)
            } catch {
                host.style = .flat
                host.cityProblem = "The City view stopped: \(error.localizedDescription)"
                stopCity()
            }
        }
        face.frame = bounds
        addSubview(face, positioned: .above, relativeTo: flat)
        city = face
        return face
    }

    /// The face that's leaving stays as it last was while the other fades in or out over it.
    private func bring(cityToFront: Bool) {
        guard cityToFront != showsCity, let city else { return }
        showsCity = cityToFront
        flat.isPaused = cityToFront
        city.isPaused = !cityToFront
        changes += 1
        let change = changes
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fade
            city.animator().alphaValue = cityToFront ? 1 : 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, change == self.changes, !cityToFront else { return }
                self.stopCity()
            }
        }
    }

    private func stopCity() {
        changes += 1
        showsCity = false
        flat.isPaused = false
        city?.isPaused = true
        city?.isHidden = true
        city?.alphaValue = 0
        host.canDrawCity = false
    }
}

/// A view that one renderer draws, as often as the screen shows it, until it's paused.
final class CanvasFace: MTKView, MTKViewDelegate {
    var paint: @MainActor (CanvasFace) -> Void = { _ in }

    init(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        super.init(frame: .zero, device: device)
        colorPixelFormat = pixelFormat
        framebufferOnly = true
        preferredFramesPerSecond = 120
        isPaused = true
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated { paint(self) }
    }
}
