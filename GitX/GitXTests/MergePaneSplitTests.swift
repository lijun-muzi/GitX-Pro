import AppKit
import SwiftUI
import Testing
@testable import GitX

struct MergePaneSplitTests {
    @Test func defaultAndIndependentDragsIncludeTheSeparators() {
        let split = MergePaneSplit()
        let equal = split.widths(for: 1080)
        #expect(equal.left == 360 && equal.center == 360 && equal.right == 360)
        let expanded = split.moving(.left, by: 70, in: 1080)
        let left = expanded.widths(for: 1080)
        #expect(left.left == 430 && left.center == 290 && left.right == 360)
        let both = expanded.moving(.right, by: -42, in: 1080).widths(for: 1080)
        #expect(both.left == 430 && both.center == 248 && both.right == 402)
        #expect(expanded.moving(.right, by: 0, in: 1080) == expanded)
        #expect(expanded.moving(.right, by: .nan, in: 1080) == expanded)
    }

    @Test func resizingClampsWithoutLosingThePreferredProportions() {
        let original = MergePaneSplit().moving(.left, by: 260, in: 1440)
        let wide = original.widths(for: 1440)
        for width: CGFloat in [0, 1, 235, 460, 540.5, 720, 1280.5, 2200] {
            for edge: MergePaneSplit.Boundary in [.left, .right] {
                for delta: CGFloat in [-5000, -20, 0, 20, 5000] {
                    let widths = original.moving(edge, by: delta, in: width).widths(for: width)
                    #expect(widths.left + widths.center + widths.right == width)
                    #expect(min(widths.left, widths.center, widths.right) >= 0)
                    if width >= 700 {
                        #expect(widths.left >= 168 && widths.right >= 168 && widths.center >= 188)
                    }
                }
            }
        }
        let restored = original.widths(for: 1440)
        #expect(restored.left == wide.left && restored.center == wide.center && restored.right == wide.right)
        #expect(MergePaneSplit.listWidth(208, in: 1288) == 208)
        #expect(MergePaneSplit.listWidth(-20, in: 1288) == 164)
        #expect(MergePaneSplit.listWidth(800, in: 1288) > 500)
        #expect(MergePaneSplit.listWidth(800, in: 900) <= 350)
        #expect(MergePaneSplit.listWidth(380, in: 1440) == 380)
    }

    @Test @MainActor func nativeDragTargetsPreserveEditorIdentityAndStayOffTheControls() async throws {
        let paths = ["虚构目录/Long file name with an unusually detailed description 🛶.txt", "Demo/Two.txt"]
        let session = MergeReviewSession(repoPath: "Synthetic", files: paths.map {
            GitFileChange(path: $0, oldPath: nil, indexKind: nil, workTreeKind: .modified, isStaged: false,
                          isUnstaged: true, isUntracked: false, isConflicted: true, conflictCode: "UU")
        }, selected: nil)
        let request = try #require(session.request)
        await session.load(request, inline: nil) { _, path in
            let parsed = ConflictParser.parse(text: "<<<<<<< HEAD\n青\n=======\n蓝\n>>>>>>> demo\n", path: path)
            return MergeReviewSnapshot(parsed: parsed, ours: "青\n", theirs: "蓝\n",
                                       oursRanges: [1: NSRange(location: 0, length: 1)],
                                       theirsRanges: [1: NSRange(location: 0, length: 1)])
        }
        let document = try #require(session.current)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1288, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: MergeReviewColumns(session: session, lang: .zhHans) { split in
            VStack(spacing: 0) {
                MergeReviewHeadings(document: document, status: .init(), operation: nil, lang: .zhHans, split: split)
                MergeSplitProbe(split: split)
            }
        })
        host.sizingOptions = []
        window.contentView = host

        func settle() async throws {
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? {
            host.superview?.hitTest(host.convert(CGPoint(x: x, y: y), to: host.superview))
        }
        typealias Handle = HorizontalResizeHandle.HandleView
        func drag(_ x: CGFloat, _ y: CGFloat, delta: CGFloat, clicks: Int = 1) async throws {
            let view = try #require(hit(x, y) as? Handle)
            let start = host.convert(CGPoint(x: x, y: y), to: nil)
            func event(_ type: NSEvent.EventType, _ movement: CGFloat) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: start.x + movement, y: start.y),
                                               modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                               clickCount: clicks, pressure: 1))
            }
            view.mouseDown(with: try event(.leftMouseDown, 0))
            if clicks == 1 {
                view.mouseDragged(with: try event(.leftMouseDragged, delta * 0.5))
                try await settle()
                view.mouseDragged(with: try event(.leftMouseDragged, delta))
            }
            view.mouseUp(with: try event(.leftMouseUp, delta))
            try await settle()
        }

        try await settle()
        let editor = try #require(hit(700, 240) as? MergeSplitProbe.View)
        for x: CGFloat in [208, 568, 928] {
            #expect(hit(x - 8, 24) is Handle)
            #expect(hit(x + 8, 24) is Handle)
            #expect(hit(x, 300) is Handle)
        }
        // Both arrow gutters and the result's confirmation button start
        // four points from their divider. Scroll knobs end three points short.
        #expect(!(hit(208 - 3.5, 200) is Handle))
        #expect(hit(568 - 4.5, 200) === editor)
        #expect(hit(928 - 3.5, 200) === editor)
        for x: CGFloat in [568, 928] {
            #expect(hit(x + 3.5, 200) is Handle)
            #expect(hit(x + 4.5, 200) === editor)
            #expect(hit(x, 490) === editor)
        }
        try await drag(568, 24, delta: 70)
        try await drag(928, 300, delta: -42)
        #expect(hit(638, 300) is Handle && hit(886, 24) is Handle)
        let preferred = editor.split
        #expect(preferred.widths(for: 1080).center == 248)
        try await drag(208, 240, delta: 160)
        #expect(hit(368, 24) is Handle)
        #expect(editor.convert(editor.bounds, to: host).minX == 368)
        window.setContentSize(CGSize(width: 850, height: 440))
        try await settle()
        #expect(editor.convert(editor.bounds, to: host).width >= 550)
        window.setContentSize(CGSize(width: 1288, height: 500))
        try await settle()
        #expect(hit(368, 300) is Handle)
        try await drag(368, 24, delta: 0, clicks: 2)
        #expect(editor.split == preferred)
        session.select(paths[1])
        try await settle()
        #expect(hit(638, 300) === editor)
        #expect(hit(208, 24) is Handle)
        session.select(paths[0])
        try await settle()
        #expect(hit(638, 300) is Handle)
        try await drag(638, 300, delta: 0, clicks: 2)
        #expect(editor.split == MergePaneSplit())
        #expect(hit(700, 240) === editor)
        #expect(session.current === document)
    }
}

/// A native hit target at the editor's position, with no repository or persistence.
private struct MergeSplitProbe: NSViewRepresentable {
    let split: MergePaneSplit

    final class View: NSView {
        var split = MergePaneSplit()
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ nsView: View, context: Context) { nsView.split = split }
}
