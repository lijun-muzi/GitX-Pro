import SwiftUI

extension GlassContextMenuContent {
    /// Keep the panel's size and position while Git verifies the lock, without
    /// exposing an action (or badge) based on the row's cached snapshot.
    @MainActor
    static func worktree(
        _ cached: GitWorktree, model: RepositoryWorkspaceModel, lang: AppLanguage,
        build: @escaping @MainActor (GitWorktree, GlassMenuAction) -> GlassContextMenuContent
    ) -> GlassContextMenuContent {
        let checking = GlassMenuAction(
            title: lang.t("正在检查锁定状态…", "Checking lock status…"),
            icon: "clock", tint: .secondary, isDisabled: true, action: {}
        )
        var menu = build(cached, checking)
        guard !cached.isMain else { return menu }
        menu.header?.badgeText = nil
        menu.refresh = {
            do {
                let current = try await model.refreshedWorktree(cached)
                let action = current.isLocked
                    ? GlassMenuAction(
                        title: lang.t("解锁工作树", "Unlock Worktree"),
                        icon: "lock.open", tint: Color(hex: 0x10B981),
                        action: { Task { await model.unlockWorktree(current) } }
                    )
                    : GlassMenuAction(
                        title: lang.t("锁定工作树...", "Lock Worktree..."),
                        icon: "lock.fill", tint: Color(hex: 0xF59E0B),
                        action: { model.pendingLockWorktree = current }
                    )
                return build(current, action)
            } catch {
                return GlassContextMenuContent(entries: [.action(GlassMenuAction(
                    title: lang.t("无法读取工作树，请刷新重试", "Worktree unavailable. Refresh and retry."),
                    icon: "exclamationmark.triangle", tint: .orange, isDisabled: true, action: {}
                ))])
            }
        }
        return menu
    }
}
