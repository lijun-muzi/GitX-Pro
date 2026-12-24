import AppKit
import SwiftUI
import Testing
@testable import GitX

@MainActor
struct SlimScrollerTests {
    @Test func historyViewportTracksTheClipViewAfterResize() async throws {
        var measured: CGFloat?
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: SlimScrollView([.horizontal, .vertical],
            viewportWidth: Binding(get: { measured }, set: { measured = $0 })) {
            Color.clear.frame(width: 920, height: 950)
        })
        host.sizingOptions = []
        window.contentView = host
        @MainActor func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.compactMap { scrollView(in: $0) }.first
        }
        for width: CGFloat in [920, 780, 1000] {
            window.setContentSize(NSSize(width: width, height: 240))
            host.layoutSubtreeIfNeeded()
            let scroll = try #require(scrollView(in: host))
            let expected = scroll.contentSize.width.rounded(.down)
            for _ in 0..<20 where measured != expected { await Task.yield() }
            let viewport = try #require(measured)
            #expect(viewport == expected)
            let columns = HistoryColumns(viewport: viewport, lanes: 3, overrides: [:])
            #expect(columns.scrollWidth == expected)
            #expect(columns[.date] >= 150)
        }
    }

    @Test func onlyTheVisibleThicknessChanges() {
        let vertical = NSRect(x: 3, y: 11, width: 11, height: 80)
        let horizontal = NSRect(x: 11, y: 3, width: 80, height: 11)
        for active in [false, true] {
            let width: CGFloat = active ? 6 : 4
            let v = SlimScroller.thumb(in: vertical, vertical: true, emphasized: active)
            let h = SlimScroller.thumb(in: horizontal, vertical: false, emphasized: active)
            #expect(v.width == width && v.midX == vertical.midX)
            #expect(v.minY == vertical.minY && v.height == vertical.height)
            #expect(h.height == width && h.midY == horizontal.midY)
            #expect(h.minX == horizontal.minX && h.width == horizontal.width)
        }
        let thin = NSRect(x: 0, y: 0, width: 3, height: 40)
        #expect(SlimScroller.thumb(in: thin, vertical: true, emphasized: true) == thin)
    }

    @Test func installingTwiceKeepsBothNativeScrollersAndSystemStyle() throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 800))
        let style = scroll.scrollerStyle
        SlimScroller.install(in: scroll)
        let v = try #require(scroll.verticalScroller as? SlimScroller)
        let h = try #require(scroll.horizontalScroller as? SlimScroller)
        SlimScroller.install(in: scroll)
        #expect(scroll.verticalScroller === v && scroll.horizontalScroller === h)
        #expect(scroll.scrollerStyle == style)
        #expect(SlimScroller.isCompatibleWithOverlayScrollers)
        scroll.contentView.scroll(to: NSPoint(x: 100, y: 120))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.origin == NSPoint(x: 100, y: 120))
    }
}
