import AppKit
import SwiftUI

/// Propose the initial size independently of the content's current ideal size.
/// Opening a file, toggling line wrap or updating the counts must not refit a sheet.
struct MergeReviewLayout: PresentationSizing {
    let initial: CGSize

    static func sheetSize(for visible: CGSize?) -> CGSize {
        let target = CGSize(width: 1380, height: 820)
        guard let visible else { return target }
        return CGSize(width: min(target.width, max(1, floor(visible.width * 0.92))),
                      height: min(target.height, max(1, min(floor(visible.height * 0.92), visible.height - 80))))
    }

    var minimum: CGSize {
        CGSize(width: min(760, initial.width), height: min(460, initial.height))
    }

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(initial)
    }
}

/// Resolve input in this sheet only. The key window might belong to another workspace.
@MainActor final class MergeReviewInput {
    weak var host: NSView?

    var hasMarkedText: Bool {
        (host?.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }
}

extension View {
    func mergeReviewWindow(initial: CGSize, input: MergeReviewInput) -> some View {
        let layout = MergeReviewLayout(initial: initial)
        return frame(minWidth: layout.minimum.width, idealWidth: initial.width, maxWidth: .infinity,
                     minHeight: layout.minimum.height, idealHeight: initial.height, maxHeight: .infinity)
            .background {
                MergeReviewWindowAccess(minimum: layout.minimum, input: input)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .presentationSizing(layout)
    }
}

/// Let AppKit track all edges and corners, including a drag that leaves the sheet.
private struct MergeReviewWindowAccess: NSViewRepresentable {
    let minimum: CGSize
    let input: MergeReviewInput

    func makeNSView(context: Context) -> MergeReviewWindowView { MergeReviewWindowView() }

    func updateNSView(_ view: MergeReviewWindowView, context: Context) {
        view.minimum = minimum
        input.host = view
    }
}

final class MergeReviewWindowView: NSView {
    var minimum: CGSize = .zero

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // SwiftUI installs the hosting view just before beginSheet. Never change
        // the style of the presenting window or of an unattached preview.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, window.isSheet, window.sheetParent != nil else { return }
            window.styleMask.insert(.resizable)
            window.contentMinSize = self.minimum
        }
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        // A SwiftUI presentation can reset the AppKit minimum between drags.
        guard let window, window.isSheet, window.sheetParent != nil else { return }
        window.contentMinSize = minimum
    }
}
