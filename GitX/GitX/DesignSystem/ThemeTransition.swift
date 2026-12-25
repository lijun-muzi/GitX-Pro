import AppKit
import QuartzCore

// Native take on LeiBox's Glass Theme Toggle (Bilal Abdullah Gürşen).
// https://leibox.pantoria.cn/docs/animations/liquid-glass-theme-toggle
// Only the old appearance is frozen. The controls underneath remain live.
@MainActor
enum ThemeTransition {
    private static let key = "GitX.ThemeTransition"

    static func perform(_ change: () -> Void) {
        guard let app = NSApp else { return change() }
        let workspace = NSWorkspace.shared
        let windows = app.windows.filter {
            $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
                && $0.canBecomeMain && !($0 is NSPanel)
        }
        guard !workspace.accessibilityDisplayShouldReduceMotion,
              !workspace.accessibilityDisplayShouldIncreaseContrast else {
            for window in windows {
                window.contentView?.layer?.removeAnimation(forKey: key)
                window.contentView?.layer?.sublayers?.first { $0.name == key }?.removeFromSuperlayer()
            }
            return change()
        }

        let before = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        // A click can arrive before its window becomes key.
        let event = app.currentEvent
        let active = windows.first { $0 === event?.window }
            ?? windows.first(where: \.isKeyWindow) ?? windows.first(where: \.isMainWindow)
        let sweep = active.flatMap { prepare(in: $0, event: event) }
        change()
        let after = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        guard before != after else { return }
        for window in windows {
            guard let layer = window.contentView?.layer else { continue }
            layer.removeAnimation(forKey: key)
            if window === active, let sweep {
                reveal(sweep.image, on: layer, from: sweep.origin, dark: after == .darkAqua,
                       highlight: !workspace.accessibilityDisplayShouldReduceTransparency)
            } else {
                // Don't rasterize every workspace when multiple windows are open.
                layer.sublayers?.first { $0.name == key }?.removeFromSuperlayer()
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.22
                layer.add(fade, forKey: key)
            }
        }
    }

    private static func prepare(in window: NSWindow, event: NSEvent?) -> (image: CGImage, origin: CGPoint)? {
        guard let view = window.contentView, let layer = view.layer, !view.inLiveResize,
              !view.bounds.isEmpty else { return nil }
        // The outgoing image is transient. Capture at most one pixel per point
        // and fall back to a compositor fade for very large windows.
        let size = view.bounds.size
        guard size.width * size.height <= 2_500_000,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width)),
                                            pixelsHigh: Int(ceil(size.height)), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let image = bitmap.cgImage else { return nil }
        var origin = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        if let event, event.window === window, [.leftMouseUp, .leftMouseDown].contains(event.type) {
            let point = view.convertToLayer(view.convert(event.locationInWindow, from: nil))
            if layer.bounds.contains(point) { origin = point }
        }
        return (image, origin)
    }

    // A circular feather in points even in very wide or tall windows.
    static func reveal(_ image: CGImage, on host: CALayer, from origin: CGPoint, dark: Bool, highlight: Bool) {
        let bounds = host.bounds
        guard !bounds.isEmpty else { return }
        var start = CGPoint(x: (origin.x - bounds.minX) / bounds.width,
                            y: (origin.y - bounds.minY) / bounds.height)
        var progress = 0.0
        var target = 1.0
        // Reverse the visible edge in place on a second click. The live view
        // and snapshot have swapped themes, so the mask must invert too.
        if let old = host.sublayers?.first(where: { $0.name == key }) {
            if let mask = old.sublayers?.first?.mask as? CAGradientLayer {
                let initial = (mask.animation(forKey: "sweep") as? CABasicAnimation)?.fromValue as? [NSNumber]
                start = mask.startPoint
                progress = (mask.presentation()?.locations ?? initial)?.last?.doubleValue ?? 1
                target = mask.locations?.last == 1 ? 0 : 1
            }
            old.removeFromSuperlayer()
        }
        let remaining = abs(target - progress)
        guard remaining > 0.005 else { return }
        let x = start.x * bounds.width, y = start.y * bounds.height
        let distance = hypot(max(x, bounds.width - x), max(y, bounds.height - y))
        let feather = min(88, distance * 0.16)
        let radius = distance + feather
        let end = CGPoint(x: (x + radius) / bounds.width, y: (y + radius) / bounds.height)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cover = CALayer()
        CATransaction.setCompletionBlock { [weak cover] in cover?.removeFromSuperlayer() }
        cover.name = key
        cover.frame = bounds
        cover.zPosition = 1_000
        cover.masksToBounds = true
        host.addSublayer(cover)
        let previous = CALayer()
        previous.frame = cover.bounds
        previous.contents = image
        previous.backgroundColor = (dark ? NSColor.white : NSColor(white: 0.11, alpha: 1)).cgColor
        cover.addSublayer(previous)

        func wave(_ colors: [CGColor]) -> CAGradientLayer {
            let gradient = CAGradientLayer()
            gradient.frame = cover.bounds
            gradient.type = .radial
            gradient.startPoint = start
            gradient.endPoint = end
            gradient.colors = colors
            func locations(at fraction: Double) -> [NSNumber] {
                colors.indices.map {
                    let stop = distance + feather * CGFloat($0) / CGFloat(colors.count - 1)
                    return NSNumber(value: fraction * Double(stop / radius))
                }
            }
            gradient.locations = locations(at: target)
            let travel = CABasicAnimation(keyPath: "locations")
            travel.fromValue = locations(at: progress)
            travel.toValue = gradient.locations
            travel.duration = 0.42 * max(0.35, remaining)
            travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.28, 0.08, 0.18, 1)
            gradient.add(travel, forKey: "sweep")
            return gradient
        }
        let clear = NSColor.clear.cgColor
        let opaque = NSColor.black.cgColor
        previous.mask = wave(target == 1 ? [clear, opaque] : [opaque, clear])
        if highlight {
            let tint = dark ? NSColor.systemIndigo : NSColor.systemTeal
            cover.addSublayer(wave([clear, tint.withAlphaComponent(0.14).cgColor,
                                    NSColor.white.withAlphaComponent(0.10).cgColor, clear]))
        }
        CATransaction.commit()
    }
}
