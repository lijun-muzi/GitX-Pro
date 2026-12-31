import SwiftUI

struct MergeReviewFileList: View {
    let session: MergeReviewSession
    let lang: AppLanguage

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(lang.t("冲突文件", "Conflicted Files")).font(.headline)
                Spacer()
                Text("\(session.files.count - session.detachedPaths.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            GlassHairlineDivider()
            ScrollViewReader { proxy in
                List(selection: Binding(
                    get: { session.selectedPath },
                    set: { if let path = $0 { session.select(path) } }
                )) {
                    ForEach(session.files, id: \.path) { file in
                        row(file).tag(file.path)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .onChange(of: session.selectedPath, initial: true) { _, path in
                    if let path { proxy.scrollTo(path) }
                }
            }
        }
    }

    private func row(_ file: GitFileChange) -> some View {
        let draft = session.documents[file.path]?.draft
        let dirty = draft?.isDirty == true
        let directory = file.directoryPath.isEmpty ? lang.t("根目录", "Root") : file.directoryPath
        return HStack(spacing: 7) {
            Image(systemName: dirty ? "circle.fill" : "doc")
                .font(.system(size: dirty ? 7 : 13, weight: .medium))
                .frame(width: 14)
                .accessibilityLabel(dirty ? lang.t("未保存", "Unsaved") : "")
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: file.fileName)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(verbatim: directory)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 0)
            if session.detachedPaths.contains(file.path) {
                Image(systemName: "exclamationmark.triangle")
                    .accessibilityLabel(lang.t("冲突已变化，仅保留草稿", "Conflict changed, draft only"))
            } else if let remaining = draft?.remainingCount {
                if remaining == 0 {
                    Image(systemName: "checkmark.circle")
                        .accessibilityLabel(lang.t("可暂存", "Ready to stage"))
                } else {
                    Text("\(remaining)").monospacedDigit()
                        .accessibilityLabel(lang.t("剩余 \(remaining) 处", "\(remaining) remaining"))
                }
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .help(file.path + (dirty ? lang.t(" · 未保存", " · Unsaved") : ""))
        .accessibilityElement(children: .combine)
    }
}

struct MergeReviewHeadings: View {
    let document: MergeReviewDocument
    let status: RepositoryStatusSummary
    let operation: GitOperationInProgress?
    let lang: AppLanguage

    var body: some View {
        let block = document.draft.activeAnchor?.block
        let current = status.isDetachedHead || status.currentBranch.isEmpty
            ? status.lastCommitHash.map { String($0.prefix(8)) } ?? "HEAD" : status.currentBranch
        let label = block?.theirsLabel ?? ""
        let incoming = label.isEmpty ? (operation?.sourceLabel ?? lang.t("传入版本", "Incoming version")) : label
        return HStack(spacing: 0) {
            heading(operation?.oursTitle(in: lang) ?? lang.t("当前 (HEAD)", "Current (HEAD)"),
                    detail: current, color: .blue)
            Divider()
            heading(lang.t("合并结果", "Merge Result"), detail: lang.t("可直接编辑", "Editable"),
                    color: .primary, editable: true)
            Divider()
            heading(operation?.theirsTitle(in: lang) ?? lang.t("传入分支", "Incoming"),
                    detail: incoming, color: .purple)
        }
        .frame(height: 48)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func heading(_ title: String, detail: String, color: Color, editable: Bool = false) -> some View {
        HStack(spacing: 7) {
            Image(systemName: editable ? "pencil" : "lock.fill")
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(verbatim: detail)
                    .font(.system(size: 11, design: editable ? .default : .monospaced))
                    .foregroundStyle(editable ? Color.secondary : color)
            }
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .help(title + " · " + detail)
        .accessibilityElement(children: .combine)
        .accessibilityHint(editable ? "" : lang.t("只读", "Read only"))
    }
}
