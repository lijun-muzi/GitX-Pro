import AppKit
import QuartzCore

/// An AppKit button keeps the normal keyboard, accessibility and mouse tracking
/// paths. Only the symbol moves, so it never moves the hit area into a divider.
final class MergeActionButton: NSButton {
    private final class Symbol: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private let icon = Symbol()
    private var tracking: NSTrackingArea?
    private var symbolName: String?
    private let direction: CGFloat
    private var pressed = false
    private(set) var hovered = false
    var onHover: ((Bool) -> Void)?

    init(direction: CGFloat) {
        self.direction = direction
        super.init(frame: .zero)
        title = ""
        isBordered = false
        bezelStyle = .inline
        setButtonType(.momentaryChange)
        focusRingType = .exterior
        wantsLayer = true
        layer?.cornerRadius = 5
        icon.wantsLayer = true
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        addSubview(icon)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        icon.frame = bounds
    }

    func configure(symbol: String, tint: NSColor, label: String, enabled: Bool) {
        if symbolName != symbol {
            symbolName = symbol
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        }
        if contentTintColor != tint {
            contentTintColor = tint
            icon.contentTintColor = tint
            updateAppearance(animated: false)
        }
        if toolTip != label {
            toolTip = label
            setAccessibilityLabel(label)
        }
        if isEnabled != enabled {
            isEnabled = enabled
            if !enabled { resetInteraction() }
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(visibleRect, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, !hovered else { return }
        hovered = true
        updateAppearance(animated: true)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) { resetInteraction() }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
        updateAppearance(animated: true)
        defer {
            pressed = false
            updateAppearance(animated: true)
        }
        super.mouseDown(with: event)
    }

    func resetInteraction() {
        guard hovered || pressed else { return }
        let notify = hovered
        hovered = false
        pressed = false
        updateAppearance(animated: true)
        if notify { onHover?(false) }
    }

    private func updateAppearance(animated: Bool) {
        guard let layer, let iconLayer = icon.layer else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration = pressed ? 0.055 : 0.10
        let alpha: CGFloat = pressed ? 0.24 : hovered ? 0.14 : 0
        let color = (contentTintColor ?? .controlAccentColor).withAlphaComponent(alpha).cgColor
        let shift: CGFloat = reduce ? 0 : pressed ? 2.5 : hovered ? 1.5 : 0
        let scale: CGFloat = reduce ? 1 : pressed ? 0.93 : direction == 0 && hovered ? 1.06 : 1
        let transform = CATransform3DScale(CATransform3DMakeTranslation(direction * shift, 0, 0), scale, scale, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated && !reduce {
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: iconLayer.presentation()?.transform ?? iconLayer.transform)
            move.toValue = NSValue(caTransform3D: transform)
            move.duration = duration
            move.timingFunction = CAMediaTimingFunction(name: .easeOut)
            iconLayer.add(move, forKey: "move")
            let fill = CABasicAnimation(keyPath: "backgroundColor")
            fill.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
            fill.toValue = color
            fill.duration = duration
            layer.add(fill, forKey: "fill")
        } else {
            iconLayer.removeAnimation(forKey: "move")
            layer.removeAnimation(forKey: "fill")
        }
        iconLayer.transform = transform
        layer.backgroundColor = color
        CATransaction.commit()
    }
}

/// A single non-interactive overlay over the visible portion of the result.
/// Model-layer opacity returns to zero immediately for an accepted change.
/// Only the short Core Animation presentation is visible, with no timer.
final class MergeBlockFeedback: NSView {
    private(set) var blockID: Int?
    private(set) var source: MergeDraft.Resolution?
    private(set) var preview = false
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    func clear() {
        guard blockID != nil else { return }
        blockID = nil
        source = nil
        preview = false
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    func show(id: Int, source: MergeDraft.Resolution, in rect: NSRect, preview: Bool, fragments: [NSRect]) {
        clear()
        guard !rect.isEmpty, let layer else { return }
        frame = rect
        blockID = id
        self.source = source
        self.preview = preview
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        func paint(_ frame: NSRect, _ color: NSColor, direction: CGFloat, fragment: Bool = false) {
            let strip = CALayer()
            strip.frame = frame
            strip.backgroundColor = color.cgColor
            strip.cornerRadius = fragment ? 3 : 0
            strip.opacity = preview ? 1 : 0
            layer.addSublayer(strip)
            if reduce && preview { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = preview ? 0 : 1
            fade.toValue = preview ? 1 : 0
            fade.duration = reduce ? 0.12 : preview ? 0.1 : fragment ? 0.42 : 0.24
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            strip.add(fade, forKey: "opacity")
            if !preview, !reduce, direction != 0 {
                let move = CABasicAnimation(keyPath: "transform.translation.x")
                move.fromValue = direction * 9
                move.toValue = 0
                move.duration = 0.18
                move.timingFunction = CAMediaTimingFunction(name: .easeOut)
                strip.add(move, forKey: "entry")
            }
        }

        let sides: [MergeDraft.Resolution] = source == .both ? [.ours, .theirs] : [source]
        for side in sides {
            let direction: CGFloat = side == .ours ? -1 : side == .theirs ? 1 : 0
            let color: NSColor = side == .ours ? .systemBlue : side == .theirs ? .systemPurple : .systemGreen
            let width = bounds.width / CGFloat(sides.count)
            let start = side == .theirs ? bounds.maxX - width : 0
            paint(NSRect(x: start, y: 0, width: width, height: bounds.height),
                  color.withAlphaComponent(preview ? 0.08 : 0.18), direction: direction)
            let edge = side == .theirs ? bounds.maxX - 2 : 0
            paint(NSRect(x: edge, y: 0, width: 2, height: bounds.height),
                  color.withAlphaComponent(0.88), direction: 0)
        }
        for fragment in fragments {
            paint(fragment.offsetBy(dx: -rect.minX, dy: -rect.minY),
                  NSColor.systemGreen.withAlphaComponent(0.32), direction: 0, fragment: true)
        }
    }

    /// A bounded prefix/suffix comparison isolates the changed token in short
    /// replacements. Expand to grapheme boundaries so emoji stay intact.
    static func changedRange(old: String, new: String, at offset: Int) -> NSRange? {
        guard !old.utf8.isEmpty, !new.utf8.isEmpty, old.utf8.count <= 4096, new.utf8.count <= 4096 else { return nil }
        let a = old as NSString, b = new as NSString
        var start = 0, end = b.length, previous = a.length
        while start < min(previous, end), a.character(at: start) == b.character(at: start) { start += 1 }
        while start < min(previous, end), a.character(at: previous - 1) == b.character(at: end - 1) {
            previous -= 1
            end -= 1
        }
        guard end > start, end - start <= 256 else { return nil }
        let range = b.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        return NSRange(location: range.location + offset, length: range.length)
    }
}
