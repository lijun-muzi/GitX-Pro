import AppKit
import SwiftUI

struct HorizontalResizeHandle: NSViewRepresentable {
    let onDrag: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void
    let onReset: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.handle = self
    }

    final class HandleView: NSView {
        var handle: HorizontalResizeHandle?
        // Keep both the coordinate space and the starting width stable across layout passes.
        private var drag: (origin: CGFloat, handle: HorizontalResizeHandle)?
        private var moved = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            moved = false
            if event.clickCount == 2 {
                drag = nil
                handle?.onReset()
            } else if let handle {
                drag = (event.locationInWindow.x, handle)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let drag else { return }
            let delta = (event.locationInWindow.x - drag.origin).rounded()
            guard moved || delta != 0 else { return }
            moved = true
            drag.handle.onDrag(delta)
        }

        override func mouseUp(with event: NSEvent) {
            defer { drag = nil }
            if let drag, moved { drag.handle.onEnd((event.locationInWindow.x - drag.origin).rounded()) }
        }
    }
}
