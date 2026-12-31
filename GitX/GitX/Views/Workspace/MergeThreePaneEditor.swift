import SwiftUI

/// The sheet owns file selection, headings and save actions.
struct MergeThreePaneEditor: View {
    let snapshot: MergeReviewSnapshot
    @Binding var draft: MergeDraft
    let lang: AppLanguage
    var split = MergePaneSplit()
    var wrapsLines = false

    var body: some View {
        MergeThreePaneDocument(snapshot: snapshot, draft: $draft, lang: lang, split: split, wrapsLines: wrapsLines)
            .id(draft.documentID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MergeThreePaneDocument: NSViewRepresentable {
    let snapshot: MergeReviewSnapshot
    @Binding var draft: MergeDraft
    let lang: AppLanguage
    let split: MergePaneSplit
    let wrapsLines: Bool
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> MergeThreePaneHost {
        MergeThreePaneHost(snapshot: snapshot, draft: $draft, lang: lang, enabled: enabled,
                           split: split, wrapsLines: wrapsLines)
    }

    func updateNSView(_ view: MergeThreePaneHost, context: Context) {
        view.update(draft: $draft, lang: lang, enabled: enabled, split: split, wrapsLines: wrapsLines)
    }

    static func dismantleNSView(_ view: MergeThreePaneHost, coordinator: ()) {
        view.detach()
    }
}
