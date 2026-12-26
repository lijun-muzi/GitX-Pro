import AppKit
import SwiftUI
import Testing
@testable import GitX

@MainActor
struct FileBlameTableTests {
    @Test func authorWidthProtectsCodeWithoutOverwritingThePreference() {
        let normal = FileBlameColumns(viewport: 720, preferred: .nan)
        #expect(normal.authorWidth == 96)
        #expect(normal.resized(by: -1_000) == FileBlameColumns.minAuthorWidth)
        #expect(normal.resized(by: 1_000) == 360)
        let preferred = normal.resized(by: 130)
        let narrow = FileBlameColumns(viewport: 540, preferred: preferred)
        #expect(narrow.authorWidth < preferred)
        #expect(narrow.codeWidth == FileBlameColumns.minCodeWidth)
        let wide = FileBlameColumns(viewport: 720, preferred: preferred)
        #expect(wide.authorWidth == preferred)
        #expect(wide.dividerCenter - normal.dividerCenter == 130)
        #expect(wide.dividerCenter + FileBlameColumns.hitWidth / 2 < wide.codeStart)
        #expect(wide.tableWidth(widestCode: 8, wrapsLines: false) == wide.viewport)
        #expect(wide.tableWidth(widestCode: 1_200, wrapsLines: false) == wide.codeStart + 1_200 + FileBlameColumns.inset)
        #expect(wide.tableWidth(widestCode: 1_200, wrapsLines: true) == wide.viewport)
    }

    @Test func entireDividerDragsInBothDirectionsAndResetsWithoutCoveringCode() async throws {
        let demo = try TableDemo(code: ["example"])
        defer { demo.close() }
        try await demo.layout()
        let handle = try #require(demo.find(HorizontalResizeHandle.HandleView.self))
        #expect(handle.bounds.width == 12)
        #expect(handle.bounds.height == demo.host.bounds.height)
        let start = demo.rect(handle).midX
        for y: CGFloat in [15, 43, 240] {
            #expect(demo.hit(x: start, y: y) === handle)
        }
        #expect(demo.hit(x: start + 12, y: 43) is NSTextField)
        try await demo.drag(handle, y: 240, by: 80)
        #expect(demo.rect(handle).midX == start + 80)
        #expect(demo.savedWidth == 176)
        try await demo.drag(handle, y: 43, by: -100)
        #expect(demo.rect(handle).midX == start - 20)
        #expect(demo.savedWidth == 76)
        try await demo.drag(handle, y: 15, by: 0, clicks: 2)
        #expect(demo.rect(handle).midX == start)
        #expect(demo.savedWidth == FileBlameColumns.defaultAuthorWidth)
    }

    @Test func wrappingResetsHorizontalOffsetAndReflowsSelectableCode() async throws {
        let latin = String(repeating: "a", count: 224)
        let chinese = String(repeating: "自动换行", count: 26)
        let demo = try TableDemo(code: [latin, chinese, "tail"])
        defer { demo.close() }
        try await demo.layout()
        let scroll = try #require(demo.find(NSScrollView.self))
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        let oneLine = try demo.textFrame(latin).height
        try #require(document.frame.width > clip.bounds.width)
        clip.scroll(to: NSPoint(x: document.frame.width - clip.bounds.width, y: 0))
        scroll.reflectScrolledClipView(clip)
        try await demo.layout()
        try #require(clip.bounds.minX > 0)

        demo.wrap(true)
        try await demo.layout()
        #expect(clip.bounds.minX == 0)
        #expect(document.frame.width == clip.bounds.width)
        let wrapped = try demo.textFrame(latin)
        #expect(wrapped.height > oneLine)
        #expect(try demo.textFrame(chinese).height > oneLine)
        for metadata in ["1", "aaaaaaaa", "Demo"] {
            let cell = try demo.textFrame(metadata)
            #expect(abs(cell.minY - wrapped.minY) <= 2)
        }

        let handle = try #require(demo.find(HorizontalResizeHandle.HandleView.self))
        try await demo.drag(handle, y: 50, by: 100)
        let resized = try demo.textFrame(latin)
        #expect(resized.height > wrapped.height)
        #expect(resized.minX == wrapped.minX + 100)
        demo.window.setContentSize(NSSize(width: 540, height: 420))
        try await demo.layout()
        let narrow = try demo.textFrame(latin)
        #expect(narrow.height > resized.height)
        #expect(narrow.maxX <= clip.bounds.width)
        #expect(document.frame.width == clip.bounds.width)
        #expect(demo.savedWidth == 196)

        demo.wrap(false)
        try await demo.layout()
        #expect(document.frame.width > clip.bounds.width)
        #expect(try demo.textFrame(latin).height == oneLine)
    }

    @Test func longFileMeasuresLateRowsLazilyAndKeepsTheTailWhenWrapping() async throws {
        let last = String(repeating: "demo ", count: 80) + "end"
        let demo = try TableDemo(code: Array(repeating: "sample", count: 4_999) + [last])
        defer { demo.close() }
        try await demo.layout()
        let scroll = try #require(demo.find(NSScrollView.self))
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        #expect(document.frame.width == clip.bounds.width)
        // Realizing the final row adds a horizontal scroller and may change the clip height.
        for _ in 0..<2 {
            clip.scroll(to: NSPoint(x: document.frame.width - clip.bounds.width,
                                    y: document.frame.height - clip.bounds.height))
            scroll.reflectScrolledClipView(clip)
            try await demo.layout()
        }
        try #require(clip.bounds.minX > 0)
        demo.wrap(true)
        try await demo.layout()
        #expect(clip.bounds.minX == 0)
        #expect(try demo.textFrame("5000").minY >= 32)
        let code = try demo.textFrame(last)
        #expect(code.height > 23)
        #expect(code.maxX <= clip.bounds.width)
        #expect(code.maxY <= clip.bounds.height)
        demo.wrap(false)
        try await demo.layout()
        #expect(document.frame.width > clip.bounds.width)
        #expect(try demo.textFrame(last).maxY <= clip.bounds.height)
    }
}

/// Hosts only synthetic blame rows. No workspace, Git commands or shared defaults.
@MainActor
private final class TableDemo {
    struct Root: View {
        let defaults: UserDefaults
        let lines: [FileBlameLine]
        var wraps = false

        var body: some View {
            FileBlameTable(lines: lines, wrapsLines: wraps).defaultAppStorage(defaults)
        }
    }

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    let host: NSHostingView<Root>
    let suite = "FileBlameTableTests.\(UUID())"
    var savedWidth: CGFloat { CGFloat(host.rootView.defaults.double(forKey: FileBlameColumns.widthKey)) }

    init(code: [String]) throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        let lines = code.enumerated().map { offset, text in
            FileBlameLine(number: offset + 1, hash: String(repeating: offset == 0 ? "a" : "b", count: 40),
                          author: offset == 0 ? "Demo" : "Sample", code: text, isTruncated: false)
        }
        host = NSHostingView(rootView: Root(defaults: defaults, lines: lines))
        host.sizingOptions = []
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.contentView = host
    }

    func close() {
        window.close()
        host.rootView.defaults.removePersistentDomain(forName: suite)
    }

    func wrap(_ value: Bool) {
        host.rootView.wraps = value
    }

    func layout() async throws {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func find<T: NSView>(_ type: T.Type, in view: NSView? = nil, where matches: (T) -> Bool = { _ in true }) -> T? {
        let parent = view ?? host
        if let match = parent as? T, matches(match) { return match }
        for child in parent.subviews {
            if let found = find(type, in: child, where: matches) { return found }
        }
        return nil
    }

    func rect(_ view: NSView) -> CGRect {
        view.convert(view.bounds, to: host)
    }

    func textFrame(_ value: String) throws -> CGRect {
        let field = try #require(find(NSTextField.self) { $0.stringValue == value && $0.isSelectable })
        return rect(field)
    }

    func hit(x: CGFloat, y: CGFloat) -> NSView? {
        host.superview?.hitTest(host.convert(NSPoint(x: x, y: y), to: host.superview))
    }

    func drag(_ handle: NSView, y: CGFloat, by delta: CGFloat, clicks: Int = 1) async throws {
        let start = host.convert(NSPoint(x: rect(handle).midX, y: y), to: nil)
        func mouse(_ type: NSEvent.EventType, _ dx: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + dx, y: start.y),
                                           modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: clicks, pressure: 1))
        }
        handle.mouseDown(with: try mouse(.leftMouseDown, 0))
        if clicks == 1 {
            handle.mouseDragged(with: try mouse(.leftMouseDragged, delta / 2))
            try await layout()
            handle.mouseDragged(with: try mouse(.leftMouseDragged, delta))
        }
        handle.mouseUp(with: try mouse(.leftMouseUp, delta))
        try await layout()
    }
}
