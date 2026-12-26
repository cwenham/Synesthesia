import AppKit
import ContinuumKit
import Stage
import SwiftUI
import SynesthesiaUI

/// How long the main thread is held up by the table of a pipeline's modules as their counts come in, in a window behind the
/// others. The canvas asks for the pipeline in full detail, as it does above the table in the app, but isn't drawn.
@MainActor
struct TableMeasure {
    let canvas: ContinuumStage
    let size: CGSize

    func run() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        guard let pipeline = canvas.continuum.host("host0")?.pipelines.first(where: { $0.name == "sensors" }) else { return }
        print("\nThe table of \(pipeline.modules.count) modules, in a second:")
        for (name, view) in [("no table", AnyView(Color.clear)), ("the table", AnyView(ModuleTable(modules: pipeline.modules, current: true)))] {
            let window = NSWindow(contentRect: CGRect(x: 40, y: 40, width: size.width, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            window.orderBack(nil)
            try await follow(for: 2)
            let busy = MainThreadWatch()
            let start = ContinuousClock.now, before = Measure.cpu()
            try await follow(for: 5)
            let elapsed = (ContinuousClock.now - start) / .seconds(1)
            print(String(format: "%@: %.1f ms of CPU, held up for up to %.1f ms at once, over 16 ms %.1f times", name, (Measure.cpu() - before) / elapsed, busy.longest, Double(busy.long) / elapsed))
            busy.stop()
            if let folder = ProcessInfo.processInfo.environment["MEASURE_PICTURES"], let content = window.contentView, let picture = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: picture)
                try picture.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "\(name).png"))
            }
            window.close()
        }
    }

    /// Keeps asking for the pipeline's detail, as drawing it does.
    private func follow(for seconds: Double) async throws {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            _ = canvas.frame(at: ProcessInfo.processInfo.systemUptime, viewSize: size)
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// How long the main run loop goes between waiting for something to do.
@MainActor
private final class MainThreadWatch {
    private(set) var longest = 0.0
    /// How many times it took longer than a frame at 60 Hz.
    private(set) var long = 0
    private var woke: ContinuousClock.Instant?
    private var observer: CFRunLoopObserver?

    init() {
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
        // Last of those there are, as SwiftUI and AppKit do their work just before it waits.
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, .max) { [weak self] _, activity in
            MainActor.assumeIsolated { self?.note(waiting: activity == .beforeWaiting) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func stop() { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }

    private func note(waiting: Bool) {
        guard waiting else { return woke = .now }
        guard let woke else { return }
        let took = (ContinuousClock.now - woke) / .milliseconds(1)
        longest = max(longest, took)
        if took > 16 { long += 1 }
        self.woke = nil
    }
}
