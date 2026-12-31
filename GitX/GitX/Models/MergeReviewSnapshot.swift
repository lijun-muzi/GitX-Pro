import Foundation

/// Side texts use LF. Ranges are UTF-16, excluding the last line's terminator.
/// A deletion is a zero-length insertion point, including at the end of a file.
struct MergeReviewSnapshot: Sendable {
    let parsed: ParsedConflictFile
    let ours: String
    let theirs: String
    let oursRanges: [Int: NSRange]
    let theirsRanges: [Int: NSRange]
    /// The last staged resolution in LF form, including any final newline.
    let stagedResult: String?
    private var source: MergeReviewSource?

    /// Construct a read-only sample without binding it to a workspace.
    init(parsed: ParsedConflictFile, ours: String, theirs: String,
         oursRanges: [Int: NSRange], theirsRanges: [Int: NSRange], stagedResult: String? = nil) {
        self.parsed = parsed
        self.ours = ours
        self.theirs = theirs
        self.oursRanges = oursRanges
        self.theirsRanges = theirsRanges
        self.stagedResult = stagedResult
    }

    static func load(repoPath: String, filePath: String) async throws -> MergeReviewSnapshot {
        try await load(repoPath: repoPath, filePath: filePath, runner: .shared)
    }

    static func load(repoPath: String, filePath: String, runner: GitRunner) async throws -> MergeReviewSnapshot {
        let source = try await MergeReviewSource(repoPath: repoPath, path: filePath, runner: runner)
        var snapshot = try await source.snapshot()
        snapshot.source = source
        return snapshot
    }

    static func resolvedPaths(repoPath: String) async throws -> [String] {
        try await resolvedPaths(repoPath: repoPath, runner: .shared)
    }

    static func resolvedPaths(repoPath: String, runner: GitRunner) async throws -> [String] {
        try await MergeReviewResolved.paths(in: repoPath, runner: runner)
    }

    static func loadResolved(repoPath: String, filePath: String) async throws -> MergeReviewSnapshot {
        try await loadResolved(repoPath: repoPath, filePath: filePath, runner: .shared)
    }

    static func loadResolved(repoPath: String, filePath: String, runner: GitRunner) async throws -> MergeReviewSnapshot {
        let source = try await MergeReviewSource(repoPath: repoPath, path: filePath, runner: runner, reopening: true)
        var snapshot = try await source.snapshot()
        try await source.verifyOriginal()
        snapshot.source = source
        return snapshot
    }

    func saveAndStage(result: String) async throws {
        guard let source else { throw MergeReviewError.changed }
        let text = result.replacingOccurrences(of: "\r\n", with: "\n")
        try MergeReviewSource.validateText(text)
        guard !ConflictParser.containsConflictMarkers(text),
              !text.split(separator: "\n").contains(where: { $0.hasPrefix("|||||||") }) else {
            throw MergeReviewError.markers
        }
        let content = parsed.lineEnding == "\n" ? text : text.replacingOccurrences(of: "\n", with: parsed.lineEnding)
        try await source.save(Data(content.utf8))
    }
}

enum MergeReviewError: LocalizedError, Equatable {
    case unsupported, tooLarge, mixedEndings, unaligned, changed, markers, locked, notSaved, interrupted
    case unstaged, unavailable

    var errorDescription: String? {
        switch self {
        case .unstaged:
            return L10n.t("此文件暂存后又有改动。请先保留或处理未暂存的改动，再重新解决冲突。",
                          "This file has changed since it was staged. Preserve or handle the unstaged changes before reopening it.")
        case .unavailable:
            return L10n.t("当前合并已结束或缺少匹配的冲突记录，无法重新解决此文件。请刷新后重试。",
                          "The merge ended or its conflict records no longer match this file. Refresh before reopening it.")
        case .unsupported:
            return L10n.t("冲突详情仅支持两侧都存在的普通 UTF-8 文本。请返回原冲突处理界面。",
                          "Conflict Details requires regular UTF-8 text files on both sides. Use the existing conflict controls.")
        case .tooLarge:
            return L10n.t("文件过大，无法在冲突详情中安全编辑。请使用外部编辑器。",
                          "This file is too large for Conflict Details. Use an external editor.")
        case .mixedEndings:
            return L10n.t("正文混用了 LF 和 CRLF。为保留原有换行，请使用外部编辑器处理此文件。",
                          "The file mixes LF and CRLF in its content. Use an external editor to preserve the original line endings.")
        case .unaligned:
            return L10n.t("无法将冲突标记与索引中的版本准确对应。请返回原冲突处理界面。",
                          "The conflict markers could not be matched to the indexed versions. Use the existing conflict controls.")
        case .changed:
            return L10n.t("文件、索引或 Git 操作已变化。未写入或暂存，请重新加载冲突。",
                          "The file, index, or Git operation changed. Nothing was written or staged. Reload the conflict.")
        case .markers:
            return L10n.t("结果中仍有冲突标记。请清除标记，文件尚未写入或暂存。",
                          "Remove the remaining conflict markers. Nothing was written or staged.")
        case .locked:
            return L10n.t("无法锁定 Git 索引。文件未写入或暂存，请等待其他 Git 操作完成。",
                          "Could not lock the Git index. Nothing was written or staged. Wait for other Git operations to finish.")
        case .notSaved:
            return L10n.t("无法保存合并结果。原文件已保留，未暂存。请检查文件权限和 Git 设置。",
                          "Could not save the merge result. The original file was kept and nothing was staged. Check permissions and Git settings.")
        case .interrupted:
            return L10n.t("保存时文件发生变化，工作区可能已写入，未暂存。请检查磁盘内容后重新加载。",
                          "The file changed during saving. It may have been written but was not staged. Check the working file and reload.")
        }
    }
}
