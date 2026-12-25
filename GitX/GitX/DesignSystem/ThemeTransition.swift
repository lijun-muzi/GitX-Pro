import AppKit
import Metal
import QuartzCore

// One active window follows the LeiBox day/night sweep. The other windows
// cross-fade without taking a second picture of the workspace.
@MainActor
final class ThemeTransition {
    private static let key = "GitX.ThemeTransition"
    private static var active: ThemeTransition?

    static func perform(_ change: () -> Void) {
        guard let app = NSApp else { return change() }
        let workspace = NSWorkspace.shared
        let windows = app.windows.filter {
            $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
                && $0.canBecomeMain && !($0 is NSPanel)
        }
        let motion = !workspace.accessibilityDisplayShouldReduceMotion
            && !workspace.accessibilityDisplayShouldIncreaseContrast
        let event = app.currentEvent
        let window = windows.first { $0 === event?.window }
            ?? windows.first(where: \.isKeyWindow) ?? windows.first(where: \.isMainWindow)

        let previous = active
        previous?.stop()
        for window in windows { window.contentView?.layer?.removeAnimation(forKey: key) }
        let before = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let sweep = motion && !workspace.accessibilityDisplayShouldReduceTransparency
            ? window.flatMap { ThemeTransition(window: $0, event: event) } : nil
        change()
        let after = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        guard motion, before != after else { return }
        for candidate in windows {
            guard let layer = candidate.contentView?.layer else { continue }
            if candidate === window, let sweep {
                sweep.start(on: layer, dark: after == .darkAqua, interrupting: previous)
            } else {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.22
                layer.add(fade, forKey: key)
            }
        }
    }

    private weak var view: NSView?
    private let renderer: ThemeBandRenderer
    private let image: MTLTexture
    private let surface = CAMetalLayer()
    private var origin: CGPoint
    private var dark = false
    private var reversing = false
    private var elapsed: TimeInterval = 0
    private var started: CFTimeInterval = 0
    private var link: CADisplayLink?
    private var monitor: Any?
    private var awaitingRelease = false
    private var cleanup: Task<Void, Never>?
    private var lastCommand: MTLCommandBuffer?

    private init?(window: NSWindow, event: NSEvent?) {
        guard let view = window.contentView, let layer = view.layer, !view.inLiveResize,
              !view.bounds.isEmpty, let renderer = ThemeBandRenderer.shared else { return nil }
        let size = layer.bounds.size
        // Only the temporary outgoing picture uses a reduced sample rate.
        // Bound its cost on Retina without changing the live view's scale.
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1.25, window.backingScaleFactor, sqrt(2_500_000 / (size.width * size.height)))
        guard scale >= 0.75, let bitmap = renderer.makeSnapshot(size: size, scale: scale) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let texture = renderer.texture(from: bitmap) else { return nil }
        self.view = view
        self.renderer = renderer
        image = texture
        origin = CGPoint(x: size.width / 2, y: size.height / 2)
        if let event, event.window === window, [.leftMouseUp, .leftMouseDown].contains(event.type) {
            let p = view.convert(event.locationInWindow, from: nil)
            if view.bounds.contains(p) {
                origin = CGPoint(x: p.x - view.bounds.minX,
                                 y: view.isFlipped ? p.y - view.bounds.minY : view.bounds.maxY - p.y)
            }
        }
        surface.device = renderer.queue.device
        surface.pixelFormat = .bgra8Unorm
        surface.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        surface.isOpaque = false
        surface.contentsScale = scale
        surface.drawableSize = CGSize(width: texture.width, height: texture.height)
    }

    private func start(on host: CALayer, dark: Bool, interrupting previous: ThemeTransition?) {
        guard let view else { return }
        self.dark = dark
        if let previous, previous.view === view, previous.dark != dark, previous.elapsed < 2 {
            // When the old and live themes trade places, run the same front
            // backwards with an inverted veil rather than flashing a new one.
            origin = previous.origin
            reversing = !previous.reversing
            elapsed = previous.elapsed
        }
        Self.active = self
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.name = Self.key
        surface.frame = host.bounds
        surface.zPosition = 1_000
        host.addSublayer(surface)
        // Present the exact first frame (including an interrupted sweep) in
        // the same transaction as the appearance change, with no blank frame.
        surface.presentsWithTransaction = true
        lastCommand = render()
        CATransaction.commit()
        guard lastCommand != nil else { return stop() }

        started = CACurrentMediaTime() - (reversing ? -elapsed : elapsed)
        let display = view.displayLink(target: self, selector: #selector(draw))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link = display
        display.add(to: .main, forMode: .common)
        // Release the cached picture on real interaction. Never swallow input.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown, .leftMouseDown, .leftMouseUp, .rightMouseDown]) {
            [weak self] event in
            self?.handle(event)
            return event
        }
        // A hidden or closed window can stop receiving display-link ticks.
        cleanup = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(ThemeBandFrame.duration + 0.2)) }
            catch { return }
            self?.stop()
        }
    }

    private func handle(_ event: NSEvent) {
        if event.type == .leftMouseUp {
            // Give the control this event to reverse the sweep. If a nearby
            // button was pressed instead, uncover its live feedback immediately.
            if awaitingRelease {
                awaitingRelease = false
                DispatchQueue.main.async { [weak self] in self?.stop() }
            }
            return
        }
        if event.type == .leftMouseDown, let view, event.window === view.window {
            let point = view.convert(event.locationInWindow, from: nil)
            let y = view.isFlipped ? point.y - view.bounds.minY : view.bounds.maxY - point.y
            if abs(point.x - view.bounds.minX - origin.x) < 112 && abs(y - origin.y) < 20 {
                awaitingRelease = true
                return
            }
        }
        if event.type == .keyDown, event.modifierFlags.contains([.command, .shift]),
           event.charactersIgnoringModifiers?.lowercased() == "d" { return }
        stop()
    }

    @objc private func draw() {
        guard let view, view.window?.isVisible == true, view.layer === surface.superlayer,
              view.bounds.size == surface.bounds.size, !view.inLiveResize else { return stop() }
        let time = CACurrentMediaTime() - started
        elapsed = reversing ? -time : time
        guard elapsed >= 0, elapsed < ThemeBandFrame.duration else { return stop() }
        if lastCommand?.status == .error { return stop() }
        guard lastCommand?.status == .completed else { return }
        surface.presentsWithTransaction = false
        lastCommand = render()
        if lastCommand == nil { stop() }
    }

    private func render() -> MTLCommandBuffer? {
        renderer.draw(ThemeBandFrame(elapsed: elapsed), layer: surface, image: image,
                      origin: origin, dark: dark, reversing: reversing)
    }

    private func stop() {
        link?.invalidate()
        link = nil
        cleanup?.cancel()
        cleanup = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        surface.removeFromSuperlayer()
        if Self.active === self { Self.active = nil }
    }
}
