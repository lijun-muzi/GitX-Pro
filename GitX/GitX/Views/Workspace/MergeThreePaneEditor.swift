import SwiftUI

/// The sheet owns file selection, headings and save actions.
struct MergeThreePaneEditor: View {
    let snapshot: MergeReviewSnapshot
    @Binding var draft: MergeDraft
    let lang: AppLanguage

    var body: some View {
        MergeThreePaneDocument(snapshot: snapshot, draft: $draft, lang: lang)
            .id(draft.documentID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MergeThreePaneDocument: NSViewRepresentable {
    let snapshot: MergeReviewSnapshot
    @Binding var draft: MergeDraft
    let lang: AppLanguage
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> MergeThreePaneHost {
        MergeThreePaneHost(snapshot: snapshot, draft: $draft, lang: lang, enabled: enabled)
    }

    func updateNSView(_ view: MergeThreePaneHost, context: Context) {
        view.update(draft: $draft, lang: lang, enabled: enabled)
    }

    static func dismantleNSView(_ view: MergeThreePaneHost, coordinator: ()) {
        view.detach()
    }
}
