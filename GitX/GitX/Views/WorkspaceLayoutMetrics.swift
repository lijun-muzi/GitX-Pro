import CoreGraphics

enum WorkspaceHeaderDensity: Equatable {
    case regular
    case compact
    case minimal
}

enum WorkspaceLayoutMetrics {
    static let sidebarMinUserWidth: CGFloat = 244
    static let sidebarMaxUserWidth: CGFloat = 360
    static let sidebarCompactMinWidth: CGFloat = 216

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

        let maxAllowed: CGFloat
        if windowWidth >= 1220 {
            maxAllowed = sidebarMaxUserWidth
        } else if windowWidth >= 1020 {
            maxAllowed = max(236, min(clampedPreferred, windowWidth * 0.24))
        } else {
            maxAllowed = max(sidebarCompactMinWidth, min(236, windowWidth * 0.245))
        }

        return min(clampedPreferred, maxAllowed).rounded(.down)
    }

    /// Calculates the branch/stash drawer width based on the available workspace width.
    static func refDrawerWidth(for workspaceWidth: CGFloat) -> CGFloat {
        guard workspaceWidth > 0 else { return refDrawerRegularWidth }
        if workspaceWidth >= 900 {
            return refDrawerRegularWidth
        }
        if workspaceWidth >= 760 {
            return 184
        }
        return refDrawerMinWidth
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
