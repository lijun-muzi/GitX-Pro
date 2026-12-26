import SwiftUI
import Testing
@testable import GitX

@MainActor
struct HistoryPaneLayoutTests {
    @Test func restoresEachRepositoryIndependentlyAndFallsBackToSplit() throws {
        let suite = "HistoryPaneLayoutTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID(), second = UUID()
        func preference(_ id: UUID) -> AppStorage<HistoryPaneLayout> {
            HistoryPaneLayout.preference(for: id, store: defaults)
        }

        #expect(preference(first).wrappedValue == .split)
        preference(first).wrappedValue = .graphOnly
        #expect(preference(second).wrappedValue == .split)
        preference(second).wrappedValue = .detailsOnly
        #expect(preference(first).wrappedValue == .graphOnly)
        #expect(preference(second).wrappedValue == .detailsOnly)
        defaults.set("unknown", forKey: "history.paneLayout.\(first.uuidString)")
        #expect(preference(first).wrappedValue == .split)
        #expect(preference(second).wrappedValue == .detailsOnly)
    }

    @Test func dividerClampsAtBothEndsAndRestoresAfterResize() {
        let split = HistoryPaneSplit(height: 617, preferredGraphHeight: nil)
        #expect(split.graphHeight == 300)
        #expect(split.resized(by: -1_000) == 232)
        #expect(split.resized(by: 1_000) == 402)
        let preferred = split.resized(by: 50)
        let short = HistoryPaneSplit(height: 317, preferredGraphHeight: preferred)
        #expect(short.graphHeight < preferred)
        #expect(short.availableHeight - short.graphHeight >= 160)
        #expect(HistoryPaneSplit(height: 617, preferredGraphHeight: preferred).graphHeight == 350)
        #expect(HistoryPaneSplit(height: 0, preferredGraphHeight: preferred).graphHeight == 0)
    }

    @Test func switchingLayoutsKeepsBothViewsMountedAndGatesHiddenInputs() throws {
        let graph = PaneState(), details = PaneState()
        func panes(_ layout: HistoryPaneLayout, active: Bool = true) -> some View {
            HistoryPanes(layout: layout) {
                PaneProbe(state: graph)
            } details: {
                PaneProbe(state: details)
            }
            .environment(\.workspaceIsActive, active)
        }
        let host = NSHostingView(rootView: panes(.split))
        host.frame = CGRect(x: 0, y: 0, width: 420, height: 517)
        host.layoutSubtreeIfNeeded()
        let graphView = try #require(graph.view)
        let detailsView = try #require(details.view)
        #expect(graphView.frame.height == 250)
        #expect(detailsView.frame.height == 250)

        host.rootView = panes(.graphOnly)
        host.layoutSubtreeIfNeeded()
        #expect(graph.active && !details.active)
        #expect(graphView.frame.height == 517)
        host.rootView = panes(.detailsOnly)
        host.layoutSubtreeIfNeeded()
        #expect(!graph.active && details.active)
        #expect(detailsView.frame.height == 517)
        host.rootView = panes(.split)
        host.layoutSubtreeIfNeeded()
        #expect(graph.active && details.active)
        #expect(graph.view === graphView && details.view === detailsView)
        #expect(graphView.frame.height == 250 && detailsView.frame.height == 250)

        host.rootView = panes(.split, active: false)
        host.layoutSubtreeIfNeeded()
        #expect(!graph.active && !details.active)
    }

    @Test func hiddenDetailsRelinquishKeyboardAndCopyWithoutDisturbingVisibleSelections() throws {
        let files = DiffParser.parse(diffText: """
            diff --git a/sample.demo b/sample.demo
            --- a/sample.demo
            +++ b/sample.demo
            @@ -1 +1 @@
            -north
            +south
            """)
        func panes(_ layout: HistoryPaneLayout) -> some View {
            HistoryPanes(layout: layout) {
                Color.clear
            } details: {
                DiffView(files: files, headerTitle: "sample.demo", mode: .readOnly)
            }
        }
        let window = makeWindow()
        defer { window.close() }
        let search = NSTextField(string: "Demo search")
        search.frame = CGRect(x: 0, y: 525, width: 260, height: 24)
        window.contentView?.addSubview(search)
        let host = NSHostingView(rootView: panes(.split))
        host.frame = CGRect(x: 0, y: 0, width: 720, height: 516)
        window.contentView?.addSubview(host)
        func show(_ layout: HistoryPaneLayout) {
            host.rootView = panes(layout)
            host.layoutSubtreeIfNeeded()
        }
        show(.split)
        let table = try #require(find(NSTableView.self, in: host))
        let path = try #require(find(SelectableFilePath.PathTextView.self, in: host))
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try #require(window.makeFirstResponder(table))
        try #require(table.validateUserInterfaceItem(copy))
        show(.detailsOnly)
        #expect(window.firstResponder === table)
        show(.graphOnly)
        #expect(window.firstResponder !== table)
        #expect(!table.acceptsFirstResponder)
        #expect(!table.validateUserInterfaceItem(copy))
        show(.split)
        #expect(table.selectedRow == 1)
        #expect(table.validateUserInterfaceItem(copy))

        try #require(window.makeFirstResponder(path))
        let range = NSRange(location: 1, length: 3)
        path.setSelectedRange(range)
        show(.detailsOnly)
        #expect(window.firstResponder === path && path.selectedRange() == range)
        show(.graphOnly)
        #expect(window.firstResponder !== path)
        #expect(!path.acceptsFirstResponder)
        show(.split)
        try #require(window.makeFirstResponder(search))
        let editor = try #require(search.currentEditor())
        editor.selectedRange = range
        show(.graphOnly)
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange == range)
    }

    @Test(arguments: [true, false])
    func hidingMultilineEditorReleasesItsKeyboardFocus(immediately: Bool) async throws {
        func panes(_ layout: HistoryPaneLayout) -> some View {
            HistoryPanes(layout: layout) {
                Color.clear
            } details: {
                VStack { TextEditor(text: .constant("Draft")) }.workspaceInput()
            }
        }
        let window = makeWindow()
        defer { window.close() }
        let host = NSHostingView(rootView: panes(.split))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let editor = try #require(find(NSTextView.self, in: host))
        try #require(window.makeFirstResponder(editor))
        if !immediately {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        try #require(window.firstResponder === editor)
        host.rootView = panes(.graphOnly)
        host.layoutSubtreeIfNeeded()
        let deadline = ContinuousClock.now + .seconds(1)
        while window.firstResponder === editor && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(window.firstResponder !== editor)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 560),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        return window
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.compactMap { find(type, in: $0) }.first
    }

    private final class PaneState {
        weak var view: NSView?
        var active = false
    }

    private struct PaneProbe: NSViewRepresentable {
        let state: PaneState
        @Environment(\.workspaceIsActive) private var active

        func makeNSView(context: Context) -> NSView { NSView() }

        func updateNSView(_ nsView: NSView, context: Context) {
            state.view = nsView
            state.active = active
        }
    }
}
