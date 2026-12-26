import AppKit
import SwiftUI

/// A single-line title. Keep the full path in the text storage, including when the middle is elided.
struct SelectableFilePath: NSViewRepresentable {
    let path: String
    let copyMenu: FileCopyMenu?

    func makeNSView(context: Context) -> Viewport {
        Viewport(frame: .zero)
    }

    func updateNSView(_ viewport: Viewport, context: Context) {
        viewport.text.setWorkspaceInputActive(context.environment.workspaceIsActive)
        viewport.text.copyMenu = copyMenu
        viewport.configure(path, font: .monospacedSystemFont(ofSize: 12, weight: .semibold), color: .labelColor)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Viewport, context: Context) -> CGSize? {
        let size = nsView.intrinsicContentSize
        return CGSize(width: min(proposal.width ?? .infinity, size.width), height: size.height)
    }

    final class Viewport: NSClipView {
        let text = PathTextView(frame: .zero)
        private var titleSize = NSSize.zero

        override init(frame: NSRect) {
            super.init(frame: frame)
            drawsBackground = false
            text.drawsBackground = false
            text.isEditable = false
            text.isSelectable = true
            text.isRichText = false
            text.isVerticallyResizable = false
            text.isHorizontallyResizable = false
            text.textContainerInset = .zero
            text.textContainer?.lineFragmentPadding = 0
            text.textContainer?.widthTracksTextView = true
            text.textContainer?.maximumNumberOfLines = 1
            text.textContainer?.lineBreakMode = .byTruncatingMiddle
            documentView = text
        }

        required init?(coder: NSCoder) { nil }

        override var intrinsicContentSize: NSSize { titleSize }

        func configure(_ path: String, font: NSFont, color: NSColor) {
            guard text.string != path || text.font != font || text.textColor != color else { return }
            text.string = path
            text.font = font
            text.textColor = color
            text.toolTip = path
            let width = (path as NSString).size(withAttributes: [.font: font]).width
            titleSize = NSSize(width: ceil(width), height: ceil(font.ascender - font.descender + font.leading))
            invalidateIntrinsicContentSize()
            text.collapse()
        }

        override func layout() {
            super.layout()
            text.fitToViewport()
        }
    }

    final class PathTextView: NSTextView {
        var copyMenu: FileCopyMenu?
        private var expanded = false

        override var acceptsFirstResponder: Bool { !isHidden && super.acceptsFirstResponder }

        func fitToViewport() {
            guard let clip = superview as? Viewport else { return }
            var size = clip.bounds.size
            if expanded { size.width = max(size.width, clip.intrinsicContentSize.width) }
            if frame.size != size { setFrameSize(size) }
        }

        func collapse() {
            expanded = false
            setSelectedRange(NSRange(location: 0, length: 0))
            fitToViewport()
            (superview as? NSClipView)?.scroll(to: .zero)
        }

        // Keep the clicked filename or directory under the pointer as the hidden middle is revealed.
        func revealPath(at point: NSPoint) {
            guard !expanded, let clip = superview as? NSClipView else { return }
            let trailing = point.x > bounds.midX
            expanded = true
            fitToViewport()
            if trailing { clip.scroll(to: NSPoint(x: bounds.width - clip.bounds.width, y: 0)) }
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            revealPath(at: convert(event.locationInWindow, from: nil))
            super.mouseDown(with: event)
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            collapse()
            return true
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let copyMenu else { return super.menu(for: event) }
            let menu = NSMenu()
            if selectedRange().length > 0 {
                let title = copyMenu.lang.t("复制所选文本", "Copy Selected Text")
                menu.addItem(withTitle: title, action: #selector(copy(_:)), keyEquivalent: "c").target = self
                menu.addItem(.separator())
            }
            for action in copyMenu.actions {
                let item = menu.addItem(withTitle: action.title, action: #selector(copyPath(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: action.icon, accessibilityDescription: nil)
                item.representedObject = action
            }
            return menu
        }

        @objc private func copyPath(_ item: NSMenuItem) {
            (item.representedObject as? GlassMenuAction)?.action()
        }
    }
}
