import AppKit
import CoreText

/// A visual layout for one source line. Continuations never become selectable table rows.
enum DiffLineWrap: Sendable {
    case fixed(length: Int, columns: Int)
    case measured(ends: [Int])

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let advance = ("MMMMMMMMMM" as NSString).size(withAttributes: [.font: font]).width / 10
    static let lineHeight: CGFloat = 17

    var count: Int {
        switch self {
        case let .fixed(length, columns): return (length + columns - 1) / columns
        case let .measured(ends): return ends.count
        }
    }

    func range(at index: Int) -> NSRange {
        switch self {
        case let .fixed(length, columns):
            let start = index * columns
            return NSRange(location: start, length: min(columns, length - start))
        case let .measured(ends):
            let start = index == 0 ? 0 : ends[index - 1]
            return NSRange(location: start, length: ends[index] - start)
        }
    }

    /// Return nil for a line that fits. Plain ASCII needs no glyph buffer or per-fragment storage,
    /// even for a multi-megabyte minified file. Tabs and fallback fonts require real shaping.
    static func layout(_ text: String, width: CGFloat) -> Self? {
        guard !text.isEmpty else { return nil }
        let columns = max(1, Int(width / advance))
        let length = text.utf16.count
        if length == text.utf8.count, !containsTab(text) {
            return length > columns ? .fixed(length: length, columns: columns) : nil
        }
        let source = text as NSString
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var start = 0
        var ends: [Int] = []
        while start < length {
            guard !Task.isCancelled else { return nil }
            let fit = CTTypesetterSuggestClusterBreak(typesetter, start, Double(width))
            if fit >= length - start, start == 0 { return nil }
            // An indivisible glyph can be wider than the available space.
            start = fit > 0 ? start + fit : NSMaxRange(source.rangeOfComposedCharacterSequence(at: start))
            ends.append(start)
        }
        return ends.count > 1 ? .measured(ends: ends) : nil
    }

    private static func containsTab(_ text: String) -> Bool {
        // Avoid iterating millions of bytes in Swift on every resize of a long ASCII line.
        text.utf8.withContiguousStorageIfAvailable { bytes in
            guard let start = bytes.baseAddress else { return false }
            return memchr(start, 9, bytes.count) != nil
        } ?? text.utf8.contains(9)
    }
}
