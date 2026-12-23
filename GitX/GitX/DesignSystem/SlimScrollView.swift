import AppKit
import SwiftUI

/// Retain AppKit's scroll gestures, full hit area, accessibility and overlay fading.
/// Only the drawing changes, never the user's system preference for scroll bars.
final class SlimScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    static func thumb(in rect: NSRect, vertical: Bool, emphasized: Bool) -> NSRect {
        let thickness: CGFloat = emphasized ? 6 : 4
        let inset = max(0, ((vertical ? rect.width : rect.height) - thickness) / 2)
        return rect.insetBy(dx: vertical ? inset : 0, dy: vertical ? 0 : inset)
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let active = hitPart == .knob || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let thumb = Self.thumb(in: knob, vertical: bounds.height > bounds.width, emphasized: active)
        let radius = min(thumb.width, thumb.height) / 2
        NSColor.labelColor.withAlphaComponent(active ? 0.65 : 0.35).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: radius, yRadius: radius).fill()
    }

    static func install(in scrollView: NSScrollView) {
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        if let vertical = scrollView.verticalScroller, !(vertical is SlimScroller) {
            scrollView.verticalScroller = SlimScroller(frame: vertical.frame)
        }
        if let horizontal = scrollView.horizontalScroller, !(horizontal is SlimScroller) {
            scrollView.horizontalScroller = SlimScroller(frame: horizontal.frame)
        }
    }
}

struct SlimScrollView<Content: View>: View {
    let axes: Axis.Set
    let content: Content

    init(_ axes: Axis.Set = .vertical, @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.content = content()
    }

    var body: some View {
        ScrollView(axes) {
            content.background { ScrollerInstaller().allowsHitTesting(false) }
        }
    }
}

private struct ScrollerInstaller: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, let scroll = enclosingScrollView {
                SlimScroller.install(in: scroll)
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ nsView: Anchor, context: Context) {}
}
