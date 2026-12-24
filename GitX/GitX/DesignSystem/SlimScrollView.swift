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
    let viewportWidth: Binding<CGFloat?>?
    let content: Content

    init(_ axes: Axis.Set = .vertical, viewportWidth: Binding<CGFloat?>? = nil, @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.viewportWidth = viewportWidth
        self.content = content()
    }

    var body: some View {
        ScrollView(axes) {
            content.background { ScrollerInstaller(viewportWidth: viewportWidth).allowsHitTesting(false) }
        }
    }
}

private struct ScrollerInstaller: NSViewRepresentable {
    let viewportWidth: Binding<CGFloat?>?

    final class Anchor: NSView {
        var viewportWidth: Binding<CGFloat?>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            guard window != nil, let scroll = enclosingScrollView else { return }
            SlimScroller.install(in: scroll)
            guard viewportWidth != nil else { return }
            // SwiftUI's container width can include a non-overlay scroller.
            // Observe the actual clip view, including changes to scrollbar style.
            let clip = scroll.contentView
            clip.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(updateWidth),
                name: NSView.frameDidChangeNotification, object: clip)
            updateWidth()
        }

        @objc private func updateWidth() {
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, let viewportWidth,
                      let width = enclosingScrollView?.contentSize.width.rounded(.down),
                      width > 0, width != viewportWidth.wrappedValue else { return }
                viewportWidth.wrappedValue = width
            }
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.viewportWidth = viewportWidth
        return anchor
    }
    func updateNSView(_ nsView: Anchor, context: Context) {
        nsView.viewportWidth = viewportWidth
    }
}
