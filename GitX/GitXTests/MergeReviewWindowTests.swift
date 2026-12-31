import AppKit
import Testing
@testable import GitX

@MainActor
struct MergeReviewWindowTests {
    @Test func initialSizeAllowsShrinkingAndFitsSmallScreens() {
        let normal = MergeReviewLayout(initial: MergeReviewLayout.sheetSize(for: CGSize(width: 1728, height: 1010)))
        #expect(normal.initial == CGSize(width: 1380, height: 820))
        #expect(normal.minimum == CGSize(width: 760, height: 460))
        for screen in [CGSize(width: 720, height: 480), CGSize(width: 1024, height: 680)] {
            let target = MergeReviewLayout(initial: MergeReviewLayout.sheetSize(for: screen))
            #expect(target.minimum.width <= target.initial.width && target.initial.width < screen.width)
            #expect(target.minimum.height <= target.initial.height && target.initial.height <= screen.height - 80)
        }
    }

    @Test func ordinaryHostDoesNotBecomeResizable() async {
        let host = MergeReviewWindowView()
        host.minimum = CGSize(width: 760, height: 460)
        let window = window(containing: host)
        defer { window.close() }
        let mask = window.styleMask
        let minimum = window.contentMinSize
        await Task.yield()
        host.viewWillStartLiveResize()
        host.viewDidEndLiveResize()
        #expect(window.styleMask == mask && !mask.contains(.resizable))
        #expect(window.contentMinSize == minimum)
    }

    @Test func unfinishedInputIsScopedToItsOwnEditor() {
        let editor = NSTextView()
        let other = NSTextView()
        let first = window(containing: editor)
        let second = window(containing: other)
        defer {
            first.close()
            second.close()
        }
        let input = MergeReviewInput()
        input.host = editor
        let separate = MergeReviewInput()
        separate.host = other
        #expect(first.makeFirstResponder(editor))
        #expect(second.makeFirstResponder(other))
        #expect(!input.hasMarkedText)
        editor.setMarkedText("yun", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        #expect(input.hasMarkedText && !separate.hasMarkedText)
        #expect(editor.markedRange() == NSRange(location: 0, length: 3))
        editor.insertText("云", replacementRange: editor.markedRange())
        #expect(!input.hasMarkedText && editor.string == "云")
        // Cancelling restores the same text without publishing a new draft revision.
        let original = editor.string
        let implicit = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("yu", selectedRange: NSRange(location: 2, length: 0), replacementRange: implicit)
        #expect(input.hasMarkedText && !separate.hasMarkedText)
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: implicit)
        #expect(!input.hasMarkedText && editor.string == original)
        input.host = nil
        #expect(!input.hasMarkedText)
    }

    private func window(containing content: NSView) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = content
        return window
    }
}
