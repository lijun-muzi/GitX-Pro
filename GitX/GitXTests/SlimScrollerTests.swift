import AppKit
import Testing
@testable import GitX

@MainActor
struct SlimScrollerTests {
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
