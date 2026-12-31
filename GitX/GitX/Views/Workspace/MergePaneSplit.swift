import Foundation

/// A shared layout for SwiftUI headings and AppKit text columns. Dividers
/// overlay the column edges, so the three widths include both separators.
struct MergePaneSplit: Equatable, Sendable {
    enum Boundary { case left, right }

    private var leftFraction: CGFloat = 1.0 / 3
    private var rightFraction: CGFloat = 1.0 / 3

    init() {}

    static let defaultListWidth: CGFloat = 208

    static func listWidth(_ preferred: CGFloat, in width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return 0 }
        let minimum = min(164, floor(width * 0.21))
        let maximum = min(floor(width * 0.46), width - min(550, floor(width * 0.72)))
        return min(maximum, max(minimum, preferred.isFinite ? preferred.rounded() : defaultListWidth))
    }

    func widths(for width: CGFloat) -> (left: CGFloat, center: CGFloat, right: CGFloat) {
        guard width.isFinite, width > 0 else { return (0, 0, 0) }
        let limits = Self.minimums(for: width)
        var left = max(limits.side, (width * leftFraction).rounded())
        var right = max(limits.side, (width * rightFraction).rounded())
        let available = width - limits.center
        if left + right > available {
            // Fit a narrower window without overwriting the user's preferred split.
            left = min(available - limits.side, max(limits.side, (available * left / (left + right)).rounded()))
            right = available - left
        }
        return (left, width - left - right, right)
    }

    /// Apply total displacement from the initial press, keeping the opposite side fixed.
    func moving(_ boundary: Boundary, by delta: CGFloat, in width: CGFloat) -> Self {
        guard width.isFinite, width > 0, delta.isFinite, delta != 0 else { return self }
        let current = widths(for: width)
        let limits = Self.minimums(for: width)
        var result = self
        switch boundary {
        case .left:
            let x = min(width - current.right - limits.center, max(limits.side, current.left + delta))
            result.leftFraction = x / width
            result.rightFraction = current.right / width
        case .right:
            let x = min(width - current.left - limits.center, max(limits.side, current.right - delta))
            result.leftFraction = current.left / width
            result.rightFraction = x / width
        }
        return result
    }

    private static func minimums(for width: CGFloat) -> (side: CGFloat, center: CGFloat) {
        (min(168, floor(width * 0.27)), min(188, floor(width * 0.29)))
    }
}
