import AppKit
import SwiftUI

struct FileTraceHistoryState {
    var query = ""
    private(set) var selection: FileHistoryEntry?

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isFiltering: Bool { !term.isEmpty }

    // A filter can temporarily hide the selection. Only a visible entry may
    // drive the preview, version actions and the origin of the Blame tab.
    var visibleSelection: FileHistoryEntry? {
        guard let selection, matches(selection, term) else { return nil }
        return selection
    }

    func results(in page: FileHistory) -> [FileHistoryEntry] {
        let term = term
        return term.isEmpty ? page.entries : page.entries.filter { matches($0, term) }
    }

    mutating func select(_ entry: FileHistoryEntry?) {
        if let entry {
            guard matches(entry, term) else { return }
        } else if visibleSelection == nil {
            // List may report deselection as the filtered row disappears.
            return
        }
        selection = entry
    }

    mutating func backToStart() { selection = nil }

    private func matches(_ entry: FileHistoryEntry, _ term: String) -> Bool {
        term.isEmpty || entry.subject.localizedCaseInsensitiveContains(term)
            || entry.author.localizedCaseInsensitiveContains(term)
            || entry.hash.localizedCaseInsensitiveContains(term)
            || entry.path.localizedCaseInsensitiveContains(term)
            || entry.oldPath?.localizedCaseInsensitiveContains(term) == true
    }
}

enum FileTraceReaderLayout {
    static let defaultWidth: CGFloat = 340
    static let dividerWidth: CGFloat = 12

    static func sheetSize(for visible: CGSize?) -> CGSize {
        let target = CGSize(width: 1120, height: 760)
        guard let visible else { return target }
        // Allow room for the sheet attachment below the host's title bar.
        return CGSize(width: min(target.width, max(1, visible.width - 48)),
                      height: min(target.height, max(1, visible.height - 80)))
    }

    static func listWidth(_ preferred: CGFloat, in total: CGFloat) -> CGFloat {
        let available = max(0, total - dividerWidth)
        let code = min(440, available * 0.54)
        let upper = min(620, floor(available - code))
        let lower = min(252, upper)
        return min(upper, max(lower, preferred.isFinite ? preferred.rounded() : defaultWidth))
    }
}

/// The key window is only an initial estimate. Follow the actual sheet parent
/// when opened from another display or moved between screens.
struct FileTraceScreen: NSViewRepresentable {
    @Binding var size: CGSize

    func makeNSView(context: Context) -> Observer { Observer() }

    func updateNSView(_ view: Observer, context: Context) {
        view.onChange = { if size != $0 { size = $0 } }
        view.fitSheet(to: size)
    }

    final class Observer: NSView {
        var onChange: ((CGSize) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard window != nil else { return }
            for name in [NSWindow.didChangeScreenNotification, NSApplication.didChangeScreenParametersNotification] {
                center.addObserver(self, selector: #selector(screenChanged(_:)), name: name, object: nil)
            }
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }

        @objc private func screenChanged(_ notification: Notification) {
            if let source = notification.object as? NSWindow, source !== window, source !== window?.sheetParent { return }
            refresh()
        }

        private func refresh() {
            guard let window, let screen = (window.sheetParent ?? window).screen else { return }
            onChange?(FileTraceReaderLayout.sheetSize(for: screen.visibleFrame.size))
        }

        func fitSheet(to size: CGSize) {
            // Changing the fitted SwiftUI frame updates the size limits, but
            // AppKit can leave an already presented sheet at its old size.
            guard let window, window.contentView?.bounds.size != size else { return }
            DispatchQueue.main.async { [weak window] in
                guard let window, window.sheetParent != nil, window.contentView?.bounds.size != size else { return }
                window.setContentSize(size)
            }
        }
    }
}

struct FileTraceHistorySplit<Sidebar: View, Preview: View>: View {
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let preview: Preview
    @AppStorage("fileTrace.historyWidth") private var preferredWidth = Double(FileTraceReaderLayout.defaultWidth)
    @State private var dragging: CGFloat?
    @State private var hovered = false
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            let total = geometry.size.width
            let width = FileTraceReaderLayout.listWidth(dragging ?? preferredWidth, in: total)
            HStack(spacing: 0) {
                sidebar.frame(width: width).workspacePanel()
                divider(width: width, total: total)
                preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var gripOpacity: Double {
        if dragging != nil { return scheme == .dark ? 0.42 : 0.38 }
        if hovered { return scheme == .dark ? 0.32 : 0.28 }
        return scheme == .dark ? 0.22 : 0.18
    }

    private func divider(width: CGFloat, total: CGFloat) -> some View {
        let hint = lang.t("拖动调整历史列表宽度，双击复原", "Drag to resize history. Double-click to reset.")
        return Color.clear
            .frame(width: FileTraceReaderLayout.dividerWidth)
            .frame(maxHeight: .infinity)
            .overlay {
                Capsule()
                    .fill(scheme == .dark ? Color.white : Color.black)
                    .frame(width: 3, height: 28)
                    .animation(.easeOut(duration: 0.1)) { $0.opacity(gripOpacity) }
                    .allowsHitTesting(false)
            }
            .overlay {
                HorizontalResizeHandle { delta in
                    dragging = FileTraceReaderLayout.listWidth(width + delta, in: total)
                } onEnd: { delta in
                    preferredWidth = FileTraceReaderLayout.listWidth(width + delta, in: total)
                    dragging = nil
                } onReset: {
                    preferredWidth = FileTraceReaderLayout.defaultWidth
                    dragging = nil
                }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .help(hint)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(lang.t("历史列表宽度", "History list width"))
            .accessibilityValue(lang.t("\(Int(width)) 点", "\(Int(width)) points"))
            .accessibilityAdjustableAction { direction in
                let delta: CGFloat = direction == .increment ? 20 : -20
                preferredWidth = FileTraceReaderLayout.listWidth(width + delta, in: total)
            }
            .accessibilityAction(named: Text(lang.t("复原宽度", "Reset width"))) {
                preferredWidth = FileTraceReaderLayout.defaultWidth
            }
    }
}
