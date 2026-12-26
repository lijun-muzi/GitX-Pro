import SwiftUI

enum HistoryPaneLayout: String, CaseIterable, Identifiable {
    case graphOnly, split, detailsOnly

    var id: Self { self }

    static func preference(for repositoryID: UUID, store: UserDefaults? = nil) -> AppStorage<Self> {
        AppStorage(wrappedValue: .split, "history.paneLayout.\(repositoryID.uuidString)", store: store)
    }

    func title(in lang: AppLanguage) -> String {
        switch self {
        case .graphOnly: return lang.t("仅提交图", "Commit Graph Only")
        case .split: return lang.t("上下分栏", "Split View")
        case .detailsOnly: return lang.t("仅详情", "Details Only")
        }
    }

    var symbol: String {
        switch self {
        case .graphOnly: return "rectangle.tophalf.filled"
        case .split: return "rectangle.split.1x2"
        case .detailsOnly: return "rectangle.bottomhalf.filled"
        }
    }
}

struct HistoryPaneSplit {
    let dividerHeight: CGFloat
    let availableHeight: CGFloat
    let graphHeight: CGFloat
    private let limits: ClosedRange<CGFloat>

    init(height: CGFloat, preferredGraphHeight: CGFloat?) {
        dividerHeight = min(17, max(0, height))
        availableHeight = max(0, height - dividerHeight)
        // The original 240/220 pt minimums included 8 pt on either side of the
        // divider and 14 pt below the details. On short windows leave extra room
        // for the file list below the commit metadata, which can wrap to two lines.
        let minGraph = min(232, (availableHeight * 0.4).rounded(.down))
        let minDetails = min(198, (availableHeight * 0.55).rounded(.down))
        limits = minGraph...(availableHeight - minDetails)
        let preferred = preferredGraphHeight ?? (availableHeight / 2).rounded()
        graphHeight = min(limits.upperBound, max(limits.lowerBound, preferred))
    }

    func resized(by delta: CGFloat) -> CGFloat {
        min(limits.upperBound, max(limits.lowerBound, graphHeight + delta.rounded()))
    }
}

struct HistoryPanes<Graph: View, Details: View>: View {
    let layout: HistoryPaneLayout
    @ViewBuilder let graph: Graph
    @ViewBuilder let details: Details

    @Environment(\.appLanguage) private var lang
    @State private var preferredGraphHeight: CGFloat?
    @GestureState private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let split = HistoryPaneSplit(height: height, preferredGraphHeight: preferredGraphHeight)
            let graphHeight = split.resized(by: dragOffset)
            // Keep the scroll views, native diff table and conflict editor mounted at
            // their split sizes while hidden. Changing layout only expands the visible pane.
            ZStack(alignment: .top) {
                graph
                    .frame(height: layout == .graphOnly ? height : graphHeight)
                    .workspacePane(visible: layout != .detailsOnly)
                details
                    .frame(height: layout == .detailsOnly ? height : split.availableHeight - graphHeight)
                    .workspacePane(visible: layout != .graphOnly)
                    .offset(y: layout == .detailsOnly ? 0 : graphHeight + split.dividerHeight)
                if layout == .split {
                    divider(split)
                        .offset(y: graphHeight)
                        .zIndex(2)
                }
            }
            .frame(width: geometry.size.width, height: height, alignment: .top)
        }
    }

    private func divider(_ split: HistoryPaneSplit) -> some View {
        Divider()
            .frame(height: split.dividerHeight)
            .contentShape(Rectangle())
            .actionPointer(.rowResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($dragOffset) { value, offset, _ in offset = value.translation.height }
                .onEnded { preferredGraphHeight = split.resized(by: $0.translation.height) })
            .onTapGesture(count: 2) { preferredGraphHeight = nil }
            .help(lang.t("拖动调整提交图高度，双击复原", "Drag to resize the commit graph. Double-click to reset."))
            .accessibilityElement()
            .accessibilityLabel(lang.t("提交图高度", "Commit Graph Height"))
            .accessibilityValue(Text("\(Int(split.graphHeight))"))
            .accessibilityAdjustableAction { direction in
                preferredGraphHeight = split.resized(by: direction == .increment ? 20 : -20)
            }
    }
}
