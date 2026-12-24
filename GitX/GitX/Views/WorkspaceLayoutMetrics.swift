import CoreGraphics

enum WorkspaceHeaderDensity: Equatable {
    case regular
    case compact
    case minimal
}

enum WorkspaceLayoutMetrics {
    static let sidebarMinUserWidth: CGFloat = 228
    static let sidebarMaxUserWidth: CGFloat = 360

    static let refDrawerRegularWidth: CGFloat = 216
    static let refDrawerMinWidth: CGFloat = 172
    static let refDrawerLeadingPadding: CGFloat = 16

    static let changesLeftMinWidth: CGFloat = 240
    static let changesRightMinWidth: CGFloat = 220

    static let historyDetailLeftMinWidth: CGFloat = 200
    static let historyDetailRightMinWidth: CGFloat = 220

    static let branchesLeftMinWidth: CGFloat = 210
    static let branchesRightMinWidth: CGFloat = 220

    /// Calculates the rendered sidebar width for the current window width without mutating
    /// the user's preferred sidebar width, so widening the window restores their preference.
    static func effectiveSidebarWidth(
        preferredWidth: CGFloat,
        windowWidth: CGFloat
    ) -> CGFloat {
        let clampedPreferred = min(sidebarMaxUserWidth, max(sidebarMinUserWidth, preferredWidth))
        guard windowWidth > 0 else { return clampedPreferred }

        // Leave both panes usable without snapping to a different width at breakpoints.
        let maxAllowed = max(sidebarMinUserWidth, windowWidth - 672)
        return min(clampedPreferred, maxAllowed).rounded(.down)
    }

    static func refDrawerWidth(for workspaceWidth: CGFloat) -> CGFloat {
        guard workspaceWidth > 0 else { return refDrawerRegularWidth }
        let fraction = min(1, max(0, (workspaceWidth - 700) / 200))
        return (refDrawerMinWidth + fraction * (refDrawerRegularWidth - refDrawerMinWidth)).rounded()
    }

    static func clampedRefDrawerWidth(_ width: CGFloat, workspaceWidth: CGFloat) -> CGFloat {
        let mainPane = max(changesLeftMinWidth + changesRightMinWidth + 1,
                           historyDetailLeftMinWidth + historyDetailRightMinWidth + 32)
        let limit = workspaceWidth - refDrawerLeadingPadding - mainPane
        return max(refDrawerMinWidth, min(width, limit))
    }

    /// Selects workspace header toolbar density based on available workspace width.
    static func headerDensity(for workspaceWidth: CGFloat) -> WorkspaceHeaderDensity {
        if workspaceWidth >= 960 {
            return .regular
        }
        if workspaceWidth >= 770 {
            return .compact
        }
        return .minimal
    }

    /// Returns true when the History view should use compact filter pills and narrower table columns.
    static func isHistoryCompact(for historyWidth: CGFloat) -> Bool {
        historyWidth > 0 && historyWidth < 680
    }
}

struct HistoryColumns {
    enum Column: String, CaseIterable {
        case graph, description, commit, author, email, date

        func clamped(_ width: CGFloat) -> CGFloat {
            let bounds: ClosedRange<CGFloat>
            switch self {
            case .graph: bounds = 58...4096
            case .description: bounds = 180...4096
            case .commit: bounds = 64...340
            case .author: bounds = 68...720
            case .email: bounds = 96...720
            case .date: bounds = 144...280
            }
            return min(bounds.upperBound, max(bounds.lowerBound, width.rounded()))
        }
    }

    private let widths: [Column: CGFloat]
    subscript(column: Column) -> CGFloat { widths[column, default: column.clamped(0)] }
    var total: CGFloat { widths.values.reduce(0, +) }

    // Leave room for the leading inset and both ends of the drawing. A decorated
    // node is 11.1 pt across including its outline, even in a very narrow column.
    static let graphPadding: CGFloat = 12
    private static let nodeInset: CGFloat = 6
    private static let graphInsets = 2 * (graphPadding + nodeInset)
    private static let minimumSpacing: CGFloat = 14
    let laneSpacing: CGFloat
    let graphOverflow: CGFloat
    let scrollWidth: CGFloat
    var canvasWidth: CGFloat { self[.graph] - 2 * Self.graphPadding }

    func graphPan(for offset: CGFloat) -> CGFloat {
        min(graphOverflow, max(0, offset))
    }

    func laneX(_ lane: Int, pan: CGFloat) -> CGFloat {
        Self.nodeInset + CGFloat(lane) * laneSpacing - pan
    }

    func centeredPan(for lane: Int) -> CGFloat {
        graphPan(for: laneX(lane, pan: 0) - canvasWidth / 2)
    }

    init(viewport: CGFloat, lanes: Int, overrides: [String: CGFloat]) {
        let gaps = CGFloat(max(1, lanes - 1))
        let drawingWidth = Self.graphInsets + gaps * Self.minimumSpacing
        let preferredHash: CGFloat = 94
        let date: CGFloat = 154
        let minimumAuthor: CGFloat = 70
        let preferredEmail: CGFloat = 120
        let preferredMessage: CGFloat = 220
        let minimumMessage = Column.description.clamped(0)
        // Pan dense graphs before pushing the identity and timestamp off screen.
        let textWidth = preferredHash + date + minimumAuthor + preferredEmail + preferredMessage
        let graphLimit = max(134, min(viewport / 3, viewport - textWidth).rounded())
        let graph = max(64, min(drawingWidth, graphLimit))
        // Compute the flexible default before applying overrides so moving a
        // divider extends the table instead of taking space from its neighbour.
        let reserved = min(graph, Column.graph.clamped(overrides[Column.graph.rawValue] ?? graph))
        // At narrow widths shorten the hash before squeezing the address.
        let budget = viewport - reserved - date
        let hash = min(preferredHash, max(68, budget - minimumMessage - minimumAuthor - preferredEmail))
        let available = budget - hash
        let extra = max(0, available - preferredMessage - minimumAuthor - preferredEmail)
        let author = min(110, minimumAuthor + (extra * 0.4).rounded())
        let targetEmail = max(preferredEmail, available - preferredMessage - author)
        let email = Column.email.clamped(min(180, targetEmail, available - minimumMessage - author))
        let description = max(minimumMessage, available - author - email)
        let defaults: [Column: CGFloat] = [.graph: graph, .description: description, .commit: hash,
                                          .author: author, .email: email, .date: date]
        widths = Dictionary(uniqueKeysWithValues: defaults.map { column, width in
            (column, column.clamped(overrides[column.rawValue] ?? width))
        })
        let graphWidth = widths[.graph, default: graph]
        laneSpacing = min(32, max(Self.minimumSpacing, (graphWidth - Self.graphInsets) / gaps))
        graphOverflow = max(0, drawingWidth - graphWidth)
        scrollWidth = max(viewport, widths.values.reduce(0, +)) + graphOverflow
    }
}
