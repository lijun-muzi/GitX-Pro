import Foundation

enum DiffLineKind: String, Hashable, Sendable {
    case context
    case addition
    case deletion
    case meta
}

struct DiffLine: Identifiable, Hashable, Sendable {
    let id: Int
    let kind: DiffLineKind
    let oldLineNumber: Int?
    let newLineNumber: Int?
    let content: String
    /// Character offset ranges inside `content` that changed relative to the paired line.
    var highlightRanges: [Range<Int>]

    init(
        id: Int,
        kind: DiffLineKind,
        oldLineNumber: Int?,
        newLineNumber: Int?,
        content: String,
        highlightRanges: [Range<Int>] = []
    ) {
        self.id = id
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.content = content
        self.highlightRanges = highlightRanges
    }
}

struct DiffHunk: Identifiable, Hashable, Sendable {
    let id: Int
    let header: String
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int
    let lines: [DiffLine]
}

/// Preview-only rows. They never enter a hunk, a patch or the +/- totals.
struct DiffContextGap: Hashable, Sendable {
    let oldStart: Int
    let newStart: Int
    let lines: [String]

    func line(at offset: Int) -> DiffLine {
        DiffLine(id: -(oldStart + offset), kind: .context,
                 oldLineNumber: oldStart + offset, newLineNumber: newStart + offset,
                 content: lines[offset])
    }
}

struct DiffFile: Identifiable, Hashable, Sendable {
    var id: String { "\(oldPath ?? "")->\(newPath)" }
    let oldPath: String?
    let newPath: String
    let isBinary: Bool
    let isTruncated: Bool
    let hunks: [DiffHunk]
    let rawText: String
    /// Keyed by the following hunk's array index. hunks.count denotes the trailing gap.
    var contextGaps: [Int: DiffContextGap] = [:]

    var additionsCount: Int {
        hunks.reduce(0) { total, hunk in
            total + hunk.lines.reduce(0) { $0 + ($1.kind == .addition ? 1 : 0) }
        }
    }

    var deletionsCount: Int {
        hunks.reduce(0) { total, hunk in
            total + hunk.lines.reduce(0) { $0 + ($1.kind == .deletion ? 1 : 0) }
        }
    }
}
