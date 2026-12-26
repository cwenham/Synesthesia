import AppKit
import CodeEditing
import MetalStage
import RealityStage
import Stage
import SwiftUI
import SynesthesiaUI

/// The Mac's canvas surface: a view that draws what a window's ``VisualizationHost`` shows, in the style it says, and turns
/// the pointer, trackpad and mouse into the visualisation's gestures, and those of the pipeline under the pointer when it
/// draws tiles that can be edited.
struct MacCanvas: NSViewRepresentable {
    let host: VisualizationHost

    /// One renderer for the app, so the glyph atlas is shared by every canvas.
    @MainActor static let renderer = StageRenderer()
    /// The City view's, once it has first been asked for: it takes a second or so to make, and a pipeline that's only read
    /// in the Flat view needn't wait for it.
    @MainActor static private(set) var city: CityRenderer?
    @MainActor private static var making: Task<CityRenderer, Error>?

    /// Makes the City view's renderer, or gives the one that's made.
    @MainActor static func makeCity() async throws -> CityRenderer {
        if let city { return city }
        let task = making ?? Task { try await CityRenderer(device: renderer?.device) }
        making = task
        do {
            let made = try await task.value
            city = made
            return made
        } catch {
            making = nil
            throw error
        }
    }

    static var provider: CanvasSurfaceProvider {
        CanvasSurfaceProvider { host in
            if renderer == nil {
                return AnyView(ContentUnavailableView("Metal isn't available", systemImage: "exclamationmark.triangle",
                                                      description: Text("The canvas needs a Metal GPU.")))
            }
            return AnyView(MacCanvas(host: host))
        }
    }

    func makeNSView(context: Context) -> CanvasView {
        CanvasView(host: host, renderer: Self.renderer!)
    }

    func updateNSView(_ view: CanvasView, context: Context) {}
}

/// Takes the pointer and keys for whichever style the canvas is drawn in. What draws it is in the ``CanvasFaces`` beneath.
final class CanvasView: NSView, NSMenuItemValidation {
    private let host: VisualizationHost
    private let faces: CanvasFaces
    private var canvas: any Visualization { host.showing }
    private var dragged = false
    /// The tile pressed on, which a drag moves.
    private var pressedTile: PressedTile?
    /// The visualisation's tiles, if it draws any that can be edited.
    private var tiles: (any TileEditing)? { canvas as? any TileEditing }
    /// The pipeline in focus, for keys and ⌘Z.
    private var stage: PipelineStage? { tiles?.focusedStage }
    /// Where the mouse went down, to tell a drag from a click.
    private var pressedAt: CGPoint = .zero

    init(host: VisualizationHost, renderer: StageRenderer) {
        self.host = host
        faces = CanvasFaces(host: host, renderer: renderer)
        super.init(frame: .zero)
        addSubview(faces)
        // Verbs from the palette and messages from probes are dropped here, as text.
        registerForDraggedTypes([.string])
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Points from the top left, as the stage has them.
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        faces.frame = bounds
    }

    /// Everything that happens over the canvas is its own, not the faces'.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func location(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseMoved(with event: NSEvent) {
        canvas.hover(at: location(of: event))
    }

    override func mouseExited(with event: NSEvent) {
        canvas.hover(at: nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragged = false
        // A drag that starts on a tile moves it, and everything under it, under the tile it's dropped on; one that
        // starts on the background moves the view.
        pressedAt = location(of: event)
        pressedTile = event.modifierFlags.contains(.command) ? nil : tiles?.pressTile(at: pressedAt)
        if event.clickCount == 2 {
            // A tile opens its text beside the canvas; a pipeline or host is zoomed into; the background shows all.
            canvas.doubleClick(at: pressedAt)
        }
    }

    /// Dragging the background moves the view; dragging a tile carries its ghost, lighting the tile it would go under.
    override func mouseDragged(with event: NSEvent) {
        let point = location(of: event)
        if let pressedTile {
            // A few points of wobble is still a click.
            guard dragged || hypot(point.x - pressedAt.x, point.y - pressedAt.y) > 4 else { return }
            dragged = true
            NSCursor.closedHand.set()
            canvas.hover(at: nil)
            pressedTile.drag(to: point)
            return
        }
        dragged = true
        NSCursor.closedHand.set()
        canvas.pan(by: CGVector(dx: event.deltaX, dy: event.deltaY), to: point)
        canvas.hover(at: nil)
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = pressedTile
        pressedTile = nil
        if let pressed, dragged {
            NSCursor.arrow.set()
            pressed.drop()
            return
        }
        if dragged {
            NSCursor.arrow.set()
            canvas.hover(at: location(of: event))
        } else if event.clickCount < 2 {
            canvas.click(at: location(of: event), modifiers: event.modifierFlags.contains(.command) ? .command : [])
        }
    }

    /// Two fingers or the wheel move the view; with ⌘ held they zoom, around the pointer.
    override func scrollWheel(with event: NSEvent) {
        let point = location(of: event)
        if event.modifierFlags.contains(.command) {
            let lines = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 40 : event.scrollingDeltaY / 4
            canvas.zoom(by: exp(lines * 0.5), at: point)
        } else {
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            canvas.pan(by: CGVector(dx: event.scrollingDeltaX * scale, dy: event.scrollingDeltaY * scale), to: point)
        }
        canvas.hover(at: point)
    }

    override func magnify(with event: NSEvent) {
        canvas.zoom(by: 1 + event.magnification, at: location(of: event))
    }

    /// Two fingers turning turn the City view, about the pointer. Let go near enough to upright, it goes the rest of the way.
    override func rotate(with event: NSEvent) {
        guard host.style == .city, host.canDrawCity else { return }
        // AppKit has the fingers' turn anticlockwise, and turning the ground that way turns the view clockwise.
        canvas.turn(by: CGFloat(event.rotation) * .pi / 180, at: location(of: event))
        canvas.hover(at: nil)
        if event.phase == .ended, abs(canvas.attitude.heading) < 7 * .pi / 180 { host.faceUp() }
    }

    override func smartMagnify(with event: NSEvent) {
        canvas.doubleClick(at: location(of: event))
    }

    // MARK: Editing

    /// ⌫ deletes the selected modules; ⌥⌫ deletes them with everything under them.
    override func keyDown(with event: NSEvent) {
        let delete = event.keyCode == 51 || event.keyCode == 117
        if delete, let stage, !stage.selection.isEmpty, let editing = stage.editing {
            editing.delete(stage.selection, branch: event.modifierFlags.contains(.option))
        } else {
            super.keyDown(with: event)
        }
    }

    /// A tile's menu: probe it, send it a message, show it in the text or its C#, or delete it. A wire's: probe it.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let stage = tiles?.pipelineStage(at: location(of: event)) else { return nil }
        let hit = stage.hit(at: location(of: event))
        if case .wire(let key)? = hit, let editing = stage.editing {
            let menu = NSMenu()
            menu.addItem(ClosureMenuItem("Probe Wire") { editing.probe(.wire(key)) })
            return menu
        }
        guard case .tile(let key)? = hit else { return nil }
        if !stage.selection.contains(key) { stage.select([key], reveal: false) }
        let keys = stage.selection
        let menu = NSMenu()
        if let editing = stage.editing {
            menu.addItem(ClosureMenuItem("Probe Output") { editing.probe(.module(key)) })
            menu.addItem(ClosureMenuItem("Send a Message…") { editing.compose(into: key) })
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem("Show in Text") { [stage] in stage.requestText(at: key) })
        if let module = stage.module(key), !module.verb.isEmpty {
            menu.addItem(ClosureMenuItem("Show C# of \(CodeSubject.name(verb: module.verb, inflections: module.inflections))") { [stage] in
                stage.requestCode(at: key)
            })
        }
        if let editing = stage.editing {
            menu.addItem(.separator())
            let label = keys.count == 1 ? "Delete" : "Delete \(keys.count) Modules"
            menu.addItem(ClosureMenuItem(label) { editing.delete(keys, branch: false) })
            menu.addItem(ClosureMenuItem(label + " with Everything Under It") { editing.delete(keys, branch: true) })
            menu.addItem(.separator())
            let hint = NSMenuItem(title: "Drag a tile onto another to move it there", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }
        return menu
    }

    /// ⌘Z on the canvas undoes the text's last change, whether it was typed or made here.
    override var undoManager: UndoManager? {
        stage?.editing?.undoManager ?? super.undoManager
    }

    @objc func undo(_ sender: Any?) {
        undoManager?.undo()
    }

    @objc func redo(_ sender: Any?) {
        undoManager?.redo()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = undoManager?.undoMenuItemTitle ?? "Undo"
            return undoManager?.canUndo ?? false
        case #selector(redo(_:)):
            item.title = undoManager?.redoMenuItemTitle ?? "Redo"
            return undoManager?.canRedo ?? false
        default:
            return true
        }
    }

    // MARK: Drops

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    /// Lights what a drop would land on: a tile, or a wire.
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.availableType(from: [.string]) != nil,
              tiles?.lightDrop(at: convert(sender.draggingLocation, from: nil)) == true else {
            tiles?.endDrop()
            return []
        }
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        tiles?.endDrop()
        canvas.hover(at: nil)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        guard let tiles, tiles.dropStage(at: point) != nil, let payload = sender.draggingPasteboard.string(forType: .string) else {
            tiles?.endDrop()
            return false
        }
        window?.makeFirstResponder(self)
        return tiles.drop(payload, at: point)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        tiles?.endDrop()
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { canvas.title }

    override func accessibilityChildren() -> [Any]? {
        guard let window else { return [] }
        return canvas.accessibilityItems().map { item in
            let onScreen = window.convertToScreen(convert(item.frame, to: nil))
            let role: NSAccessibility.Role = if case .tile = item.hit { .button } else { .unknown }
            return NSAccessibilityElement.element(withRole: role, frame: onScreen, label: item.label, parent: self)
        }
    }
}

/// A menu item that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func runAction() {
        run()
    }
}
