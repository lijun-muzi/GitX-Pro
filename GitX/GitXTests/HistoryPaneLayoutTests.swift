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
