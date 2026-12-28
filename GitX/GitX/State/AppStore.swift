import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
}

struct ActiveTabDragState: Equatable {
    let repoId: UUID
    let sourceSessionId: UUID
    var hoveredTargetSessionId: UUID?
    var hoveredInsertBeforeRepoId: UUID?
    var willTearOffToNewWindow: Bool = false
}

private final class WeakWindowBox {
    weak var window: NSWindow?
    var observer: NSObjectProtocol?

    init(_ window: NSWindow) {
        self.window = window
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

@Observable
@MainActor
final class AppStore {
    var groups: [RepositoryGroup] = []
    var repositories: [SavedRepository] = []
    var statusSummaries: [UUID: RepositoryStatusSummary] = [:]
    var showRepoRefDrawer: Bool = true
    var searchText: String = ""
    var activeFilter: RepoFilter = .all
    var settings: AppSettings = AppSettings()
    private var glassTransparencyPreview: Int?
    private var themeBeforeSweep: AppThemeMode?
    @ObservationIgnored private var themeSweepTask: Task<Void, Never>?

    // Multi-window session management
    let primarySession: WindowSession
    var windowSessions: [UUID: WindowSession] = [:]
    var activeWindowId: UUID?
    var activeTabDrag: ActiveTabDragState? = nil

    private var workspaceCache: [UUID: RepositoryWorkspaceModel] = [:]
    private var windowRegistry: [UUID: WeakWindowBox] = [:]
    private var pendingWindowOrigins: [UUID: NSPoint] = [:]
    private var isBootstrappingStore: Bool = true

    var globalStats: StatsSnapshot?
    var isLoadingGlobalStats: Bool { globalStatsRequest != nil }
    private var globalStatsRequest: Task<Void, Never>?
    @ObservationIgnored private var globalStatsRefreshPending = false
    @ObservationIgnored private var globalStatsSources: [SavedRepository] = []
    private(set) var isManuallyRefreshingStatuses = false
    @ObservationIgnored private var statusReadTimes: [UUID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var statusRefresh: (snapshot: [SavedRepository], task: Task<Void, Never>)?
    var isBatchFetching: Bool = false
    var batchProgressText: String = ""
    var toast: ToastItem?

    // Sheet & overlay state
    var showCloneSheet: Bool = false
    var showScanSheet: Bool = false
    var showSourcetreeImportSheet: Bool = false
    var showNewGroupSheet: Bool = false
    var showSettingsWindowHint: Bool = false
    let updater = AppUpdater()

    private let persistence: RepoStorePersistence
    private var toastTask: Task<Void, Never>?
    nonisolated(unsafe) private var appActiveObserver: NSObjectProtocol?

    deinit {
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
    }

    init(persistence: RepoStorePersistence = .shared) {
        self.persistence = persistence
        let catalog = persistence.loadCatalog()
        self.groups = catalog.groups.sorted { $0.sortOrder < $1.sortOrder }
        self.repositories = catalog.repositories
        let loadedSettings = persistence.loadSettings()
        self.settings = loadedSettings
        L10n.current = loadedSettings.language

        let validIds = Set(catalog.repositories.map(\.id))
        let restoredOpen = (catalog.openTabRepoIds ?? []).filter { validIds.contains($0) }
        let restoredPinned = Set((catalog.pinnedTabRepoIds ?? []).filter { validIds.contains($0) && restoredOpen.contains($0) })
        let orderedOpen = restoredOpen.filter { restoredPinned.contains($0) } + restoredOpen.filter { !restoredPinned.contains($0) }

        self.primarySession = WindowSession(
            isPrimary: true,
            selectedDestination: .dashboard,
            openTabRepoIds: orderedOpen,
            pinnedTabRepoIds: restoredPinned,
            recentRepoIds: orderedOpen,
            isSidebarVisible: true
        )
        self.windowSessions[self.primarySession.id] = self.primarySession
        self.activeWindowId = self.primarySession.id

        self.primarySession.bindVisitHandler { [weak self] repoId in
            guard let self else { return }
            self.recordRepositoryVisit(repoId, in: self.primarySession)
        }
        self.isBootstrappingStore = false

        if NSApp != nil {
            applyAppearance()
            // Warm the Metal pipeline off the input path before the first theme change.
            Task.detached(priority: .utility) { _ = ThemeBandRenderer.shared }
            appActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.settings.autoRefreshEnabled else { return }
                    self.handleAppDidBecomeActive()
                }
            }
        }
    }

    private var visibleRepositoryIDs: Set<UUID> {
        var visibleRepoIds = Set<UUID>()
        for session in windowSessions.values {
            if case let .repository(repoId) = session.selectedDestination {
                visibleRepoIds.insert(repoId)
            }
        }
        return visibleRepoIds
    }

    func handleAppDidBecomeActive() {
        for repoId in visibleRepositoryIDs {
            guard let model = workspaceCache[repoId] else { continue }
            Task {
                await model.syncIfStale()
            }
        }
    }

    // MARK: - Active Window Convenience Forwarders

    var activeSession: WindowSession {
        if let activeWindowId, let session = windowSessions[activeWindowId] {
            return session
        }
        return primarySession
    }

    var selectedDestination: NavigationDestination {
        get { activeSession.selectedDestination }
        set { activeSession.selectedDestination = newValue }
    }

    var openTabRepoIds: [UUID] {
        get { activeSession.openTabRepoIds }
        set { activeSession.openTabRepoIds = newValue }
    }

    var pinnedTabRepoIds: Set<UUID> {
        get { activeSession.pinnedTabRepoIds }
        set { activeSession.pinnedTabRepoIds = newValue }
    }

    var recentRepoIds: [UUID] {
        get { activeSession.recentRepoIds }
        set { activeSession.recentRepoIds = newValue }
    }

    var isSidebarVisible: Bool {
        get { activeSession.isSidebarVisible }
        set { activeSession.isSidebarVisible = newValue }
    }

    var showQuickSwitcher: Bool {
        get { activeSession.showQuickSwitcher }
        set { activeSession.showQuickSwitcher = newValue }
    }

    var previousRepositoryName: String? {
        activeSession.previousRepositoryName(in: repositories)
    }

    // MARK: - Window Registry & Lifecycle

    func session(for id: UUID) -> WindowSession? {
        windowSessions[id]
    }

    func otherWindowSessions(excluding sessionId: UUID) -> [WindowSession] {
        windowSessions.values
            .filter { $0.id != sessionId }
            .sorted { lhs, rhs in
                if lhs.isPrimary != rhs.isPrimary { return lhs.isPrimary }
                return lhs.displayTitle(in: repositories).localizedStandardCompare(rhs.displayTitle(in: repositories)) == .orderedAscending
            }
    }

    func registerWindow(_ window: NSWindow, for sessionId: UUID) {
        if let existing = windowRegistry[sessionId], existing.window === window {
            applyPendingOriginIfNeeded(for: sessionId, window: window)
            return
        }

        let box = WeakWindowBox(window)
        box.observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.activeWindowId = sessionId
            }
        }
        windowRegistry[sessionId] = box
        activeWindowId = sessionId
        applyPendingOriginIfNeeded(for: sessionId, window: window)
    }

    private func sessionId(for window: NSWindow) -> UUID? {
        windowRegistry.first(where: { $0.value.window === window })?.key
    }

    private func clampedOrigin(for dropPoint: NSPoint, window: NSWindow) -> NSPoint {
        let frameSize = window.frame.size
        var origin = NSPoint(x: dropPoint.x - frameSize.width * 0.25, y: dropPoint.y - frameSize.height + 40)
        if let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(dropPoint) }) ?? NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX + 12), visible.maxX - frameSize.width - 12)
            origin.y = min(max(origin.y, visible.minY + 12), visible.maxY - frameSize.height - 12)
        }
        return origin
    }

    private func applyPendingOriginIfNeeded(for sessionId: UUID, window: NSWindow) {
        guard let dropPoint = pendingWindowOrigins.removeValue(forKey: sessionId) else { return }
        let origin = clampedOrigin(for: dropPoint, window: window)
        window.setFrameOrigin(origin)
        window.makeKeyAndOrderFront(nil)
    }

    func moveWindow(for sessionId: UUID, toDropPoint dropPoint: NSPoint) {
        guard let window = windowRegistry[sessionId]?.window else { return }
        let origin = clampedOrigin(for: dropPoint, window: window)
        window.setFrameOrigin(origin)
        window.makeKeyAndOrderFront(nil)
    }

    func unregisterSecondarySession(_ sessionId: UUID) {
        guard let session = windowSessions[sessionId], !session.isPrimary else { return }
        let orphanedRepos = session.openTabRepoIds
        windowSessions.removeValue(forKey: sessionId)
        windowRegistry.removeValue(forKey: sessionId)
        pendingWindowOrigins.removeValue(forKey: sessionId)

        if activeWindowId == sessionId {
            activeWindowId = primarySession.id
        }

        for repoId in orphanedRepos {
            evictWorkspaceIfUnused(repoId)
        }
    }

    func frontmostWindowSessionId(atScreenPoint point: NSPoint) -> UUID? {
        guard let app = NSApp else { return nil }
        for window in app.orderedWindows {
            guard window.isVisible,
                  let uuid = sessionId(for: window),
                  windowSessions[uuid] != nil,
                  window.frame.contains(point) else {
                continue
            }
            return uuid
        }
        return nil
    }

    func windowSessionId(atScreenPoint point: NSPoint, excluding sourceSessionId: UUID) -> UUID? {
        guard let app = NSApp else { return nil }
        for window in app.orderedWindows {
            guard window.isVisible,
                  let uuid = sessionId(for: window),
                  uuid != sourceSessionId,
                  windowSessions[uuid] != nil,
                  window.frame.contains(point) else {
                continue
            }
            return uuid
        }
        return nil
    }

    func windowFrame(for sessionId: UUID) -> NSRect? {
        windowRegistry[sessionId]?.window?.frame
    }

    // MARK: - Active Tabs & Workspace Cache

    func workspaceModel(for repo: SavedRepository) -> RepositoryWorkspaceModel {
        if let cached = workspaceCache[repo.id] {
            return cached
        }
        let created = RepositoryWorkspaceModel(repository: repo, appStore: self)
        workspaceCache[repo.id] = created
        return created
    }

    private func evictWorkspaceIfUnused(_ repoId: UUID) {
        let stillOpenSomewhere = windowSessions.values.contains { $0.openTabRepoIds.contains(repoId) }
        if !stillOpenSomewhere, let model = workspaceCache.removeValue(forKey: repoId) {
            model.stopWatching()
        }
    }

    func openRepository(_ repoId: UUID, in targetSession: WindowSession? = nil) {
        guard repositories.contains(where: { $0.id == repoId }) else { return }
        let session = targetSession ?? activeSession
        session.selectedDestination = .repository(repoId)
    }

    private func recordRepositoryVisit(_ repoId: UUID, in session: WindowSession) {
        guard !isBootstrappingStore, repositories.contains(where: { $0.id == repoId }) else { return }
        var didChangeTabs = false
        if !session.openTabRepoIds.contains(repoId) {
            session.openTabRepoIds.append(repoId)
            didChangeTabs = true
        }
        session.recentRepoIds.removeAll { $0 == repoId }
        session.recentRepoIds.insert(repoId, at: 0)
        if didChangeTabs && session.isPrimary {
            saveCatalog()
        }
    }

    func closeTab(_ repoId: UUID, in targetSession: WindowSession? = nil) {
        let session = targetSession ?? activeSession
        guard let idx = session.openTabRepoIds.firstIndex(of: repoId) else { return }
        session.openTabRepoIds.remove(at: idx)
        session.pinnedTabRepoIds.remove(repoId)
        session.recentRepoIds.removeAll { $0 == repoId }

        if session.openTabRepoIds.isEmpty && !session.isPrimary {
            closeWindow(for: session.id)
        } else if case let .repository(activeId) = session.selectedDestination, activeId == repoId {
            if !session.openTabRepoIds.isEmpty {
                let nextIdx = min(idx, session.openTabRepoIds.count - 1)
                session.selectedDestination = .repository(session.openTabRepoIds[nextIdx])
            } else {
                session.selectedDestination = .dashboard
            }
        }

        evictWorkspaceIfUnused(repoId)
        if session.isPrimary {
            saveCatalog()
        }
    }

    func closeOtherTabs(keeping repoId: UUID, in targetSession: WindowSession? = nil) {
        let session = targetSession ?? activeSession
        let toClose = session.openTabRepoIds.filter { $0 != repoId && !session.pinnedTabRepoIds.contains($0) }
        for id in toClose {
            session.openTabRepoIds.removeAll { $0 == id }
            session.recentRepoIds.removeAll { $0 == id }
        }
        if !session.openTabRepoIds.contains(repoId), repositories.contains(where: { $0.id == repoId }) {
            session.openTabRepoIds.append(repoId)
        }
        session.selectedDestination = .repository(repoId)
        for id in toClose {
            evictWorkspaceIfUnused(id)
        }
        if session.isPrimary {
            saveCatalog()
        }
    }

    func closeAllUnpinnedTabs(in targetSession: WindowSession? = nil) {
        let session = targetSession ?? activeSession
        let toClose = session.openTabRepoIds.filter { !session.pinnedTabRepoIds.contains($0) }
        for id in toClose {
            session.openTabRepoIds.removeAll { $0 == id }
            session.recentRepoIds.removeAll { $0 == id }
        }
        if session.openTabRepoIds.isEmpty && !session.isPrimary {
            closeWindow(for: session.id)
        } else if case let .repository(activeId) = session.selectedDestination, !session.openTabRepoIds.contains(activeId) {
            session.selectedDestination = session.openTabRepoIds.first.map { .repository($0) } ?? .dashboard
        }
        for id in toClose {
            evictWorkspaceIfUnused(id)
        }
        if session.isPrimary {
            saveCatalog()
        }
    }

    func togglePinTab(_ repoId: UUID, in targetSession: WindowSession? = nil) {
        let session = targetSession ?? activeSession
        if !session.openTabRepoIds.contains(repoId) {
            session.openTabRepoIds.append(repoId)
        }
        if session.pinnedTabRepoIds.contains(repoId) {
            session.pinnedTabRepoIds.remove(repoId)
        } else {
            session.pinnedTabRepoIds.insert(repoId)
        }
        let pinned = session.openTabRepoIds.filter { session.pinnedTabRepoIds.contains($0) }
        let unpinned = session.openTabRepoIds.filter { !session.pinnedTabRepoIds.contains($0) }
        session.openTabRepoIds = pinned + unpinned
        if session.isPrimary {
            saveCatalog()
        }
    }

    func reorderTab(_ repoId: UUID, before targetRepoId: UUID?, in session: WindowSession) {
        guard let sourceIdx = session.openTabRepoIds.firstIndex(of: repoId) else {
            return
        }
        let isSourcePinned = session.pinnedTabRepoIds.contains(repoId)

        if let targetRepoId {
            guard repoId != targetRepoId,
                  let targetIdx = session.openTabRepoIds.firstIndex(of: targetRepoId) else {
                return
            }
            let isTargetPinned = session.pinnedTabRepoIds.contains(targetRepoId)
            // Respect pinned group boundary
            guard isSourcePinned == isTargetPinned else { return }

            session.openTabRepoIds.remove(at: sourceIdx)
            let insertIdx = sourceIdx < targetIdx ? targetIdx - 1 : targetIdx
            session.openTabRepoIds.insert(repoId, at: max(0, min(insertIdx, session.openTabRepoIds.count)))
        } else {
            // Move to end of the source's pinned or unpinned group
            session.openTabRepoIds.remove(at: sourceIdx)
            if isSourcePinned {
                let lastPinnedIdx = session.openTabRepoIds.lastIndex(where: { session.pinnedTabRepoIds.contains($0) })
                let insertIdx = lastPinnedIdx.map { $0 + 1 } ?? 0
                session.openTabRepoIds.insert(repoId, at: max(0, min(insertIdx, session.openTabRepoIds.count)))
            } else {
                session.openTabRepoIds.append(repoId)
            }
        }
        if session.isPrimary {
            saveCatalog()
        }
    }

    func transferTab(
        _ repoId: UUID,
        from sourceSessionId: UUID?,
        to targetSessionId: UUID,
        before targetRepoId: UUID? = nil
    ) {
        guard repositories.contains(where: { $0.id == repoId }),
              let targetSession = windowSessions[targetSessionId] else {
            return
        }

        // Same-window reorder shortcut
        if sourceSessionId == targetSessionId {
            reorderTab(repoId, before: targetRepoId, in: targetSession)
            targetSession.selectedDestination = .repository(repoId)
            return
        }

        // Insert into target session (deduplicating if already present)
        targetSession.openTabRepoIds.removeAll { $0 == repoId }
        if let targetRepoId, let targetIdx = targetSession.openTabRepoIds.firstIndex(of: targetRepoId) {
            targetSession.openTabRepoIds.insert(repoId, at: targetIdx)
        } else {
            targetSession.openTabRepoIds.append(repoId)
        }
        targetSession.recentRepoIds.removeAll { $0 == repoId }
        targetSession.recentRepoIds.insert(repoId, at: 0)
        targetSession.selectedDestination = .repository(repoId)

        // Remove from source session if this was a cross-window tab transfer
        if let sourceSessionId, let sourceSession = windowSessions[sourceSessionId] {
            sourceSession.openTabRepoIds.removeAll { $0 == repoId }
            sourceSession.pinnedTabRepoIds.remove(repoId)
            sourceSession.recentRepoIds.removeAll { $0 == repoId }

            if sourceSession.openTabRepoIds.isEmpty && !sourceSession.isPrimary {
                closeWindow(for: sourceSession.id)
            } else if case let .repository(activeId) = sourceSession.selectedDestination, activeId == repoId {
                sourceSession.selectedDestination = sourceSession.openTabRepoIds.first.map { .repository($0) } ?? .dashboard
            }
            if sourceSession.isPrimary {
                saveCatalog()
            }
        }

        if targetSession.isPrimary {
            saveCatalog()
        }

        windowRegistry[targetSessionId]?.window?.makeKeyAndOrderFront(nil)
        activeWindowId = targetSessionId
    }

    @discardableResult
    func detachTabToNewWindow(_ repoId: UUID, from sourceSessionId: UUID, screenPoint: NSPoint? = nil) -> UUID? {
        guard repositories.contains(where: { $0.id == repoId }),
              let sourceSession = windowSessions[sourceSessionId] else {
            return nil
        }

        // Prevent tearing off the sole tab of a secondary window
        if !sourceSession.isPrimary && sourceSession.openTabRepoIds.count <= 1 {
            return nil
        }

        // Remove from source session
        sourceSession.openTabRepoIds.removeAll { $0 == repoId }
        sourceSession.pinnedTabRepoIds.remove(repoId)
        sourceSession.recentRepoIds.removeAll { $0 == repoId }
        if case let .repository(activeId) = sourceSession.selectedDestination, activeId == repoId {
            sourceSession.selectedDestination = sourceSession.openTabRepoIds.first.map { .repository($0) } ?? .dashboard
        }
        if sourceSession.isPrimary {
            saveCatalog()
        }

        // Create secondary session reusing the shared workspaceCache
        let newSession = makeSecondarySession(with: repoId)
        if let screenPoint {
            pendingWindowOrigins[newSession.id] = screenPoint
        }
        return newSession.id
    }

    @discardableResult
    func openNewWindow(with repoId: UUID? = nil) -> UUID {
        let newSession = makeSecondarySession(with: repoId)
        return newSession.id
    }

    private func makeSecondarySession(with repoId: UUID?) -> WindowSession {
        let hasRepo = repoId.flatMap { id in repositories.contains(where: { $0.id == id }) ? id : nil }
        let newSession = WindowSession(
            isPrimary: false,
            selectedDestination: hasRepo.map { .repository($0) } ?? .dashboard,
            openTabRepoIds: hasRepo.map { [$0] } ?? [],
            pinnedTabRepoIds: [],
            recentRepoIds: hasRepo.map { [$0] } ?? [],
            isSidebarVisible: hasRepo == nil
        )
        newSession.bindVisitHandler { [weak self, weak newSession] id in
            guard let self, let newSession else { return }
            self.recordRepositoryVisit(id, in: newSession)
        }
        windowSessions[newSession.id] = newSession
        return newSession
    }

    private func closeWindow(for sessionId: UUID) {
        if let window = windowRegistry[sessionId]?.window {
            window.close()
        } else {
            unregisterSecondarySession(sessionId)
        }
    }

    func switchToPreviousRepository(in targetSession: WindowSession? = nil) {
        let session = targetSession ?? activeSession
        let validIds = Set(repositories.map(\.id))
        let currentId: UUID?
        if case let .repository(id) = session.selectedDestination {
            currentId = id
        } else {
            currentId = nil
        }

        if let prevId = session.recentRepoIds.first(where: { $0 != currentId && validIds.contains($0) }) {
            session.selectedDestination = .repository(prevId)
        } else if let fallbackId = session.openTabRepoIds.first(where: { $0 != currentId && validIds.contains($0) }) {
            session.selectedDestination = .repository(fallbackId)
        }
    }

    func selectAdjacentOpenTab(delta: Int, in targetSession: WindowSession? = nil) {
        let session = targetSession ?? activeSession
        guard !session.openTabRepoIds.isEmpty else { return }
        if case let .repository(activeId) = session.selectedDestination,
           let idx = session.openTabRepoIds.firstIndex(of: activeId) {
            let count = session.openTabRepoIds.count
            let next = (idx + delta + count) % count
            session.selectedDestination = .repository(session.openTabRepoIds[next])
        } else if let first = session.openTabRepoIds.first {
            session.selectedDestination = .repository(first)
        }
    }

    func selectActiveWorkspaceTab(_ tab: WorkspaceTab) {
        guard case let .repository(activeId) = activeSession.selectedDestination,
              let repo = repositories.first(where: { $0.id == activeId }) else { return }
        workspaceModel(for: repo).selectedTab = tab
    }

    // MARK: - Theme & Appearance

    func setBackgroundStyle(_ style: AppBackgroundStyle) {
        guard settings.backgroundStyle != style else { return }
        settings.backgroundStyle = style
        persistence.saveSettings(settings)
    }

    // All windows share the preview. Dragging shouldn't write the settings file
    // at every tick or restart the file watchers.
    var glassTransparency: Int { glassTransparencyPreview ?? settings.glassTransparency }

    func setGlassTransparency(_ value: Int, preview: Bool = false) {
        let percentage = GlassTransparency.normalized(value)
        if preview {
            glassTransparencyPreview = percentage
            return
        }
        glassTransparencyPreview = nil
        guard settings.glassTransparency != percentage else { return }
        settings.glassTransparency = percentage
        persistence.saveSettings(settings)
    }

    func finishGlassTransparencyPreview() {
        if let glassTransparencyPreview { setGlassTransparency(glassTransparencyPreview) }
    }

    // Let the picker change immediately while the windows still display the
    // outgoing theme. Capturing a full window during the spring stalls it.
    var displayedThemeMode: AppThemeMode { themeBeforeSweep ?? settings.themeMode }

    func setThemeMode(_ mode: AppThemeMode, fromPicker: Bool = false) {
        guard settings.themeMode != mode else { return }
        themeSweepTask?.cancel()
        themeSweepTask = nil
        let old = displayedThemeMode
        themeBeforeSweep = old == mode ? nil : old
        settings.themeMode = mode
        persistence.saveSettings(settings)
        guard old != mode else { return }
        themeSweepTask = ThemeTransition.perform(to: mode, fromPicker: fromPicker) { [weak self] in
            guard let self else { return }
            self.themeBeforeSweep = nil
            self.applyAppearance()
        }
    }

    func setLanguage(_ language: AppLanguage) {
        guard settings.language != language else { return }
        settings.language = language
        L10n.current = language
        saveSettings()
    }

    func setChangesViewMode(_ mode: ChangesViewMode) {
        guard settings.changesViewMode != mode else { return }
        settings.changesViewMode = mode
        saveSettings()
        for id in visibleRepositoryIDs {
            workspaceCache[id]?.refreshDiffForModeChange()
        }
    }

    func setUseChangesTreeView(_ enabled: Bool) {
        guard settings.useChangesTreeView != enabled else { return }
        settings.useChangesTreeView = enabled
        saveSettings()
        for model in workspaceCache.values {
            model.refreshTreeListsForSettingChange()
        }
    }

    func loadChangeListState(for repoId: UUID) -> RepoChangeListState {
        persistence.loadChangeListState(for: repoId)
    }

    func saveChangeListState(_ state: RepoChangeListState, for repoId: UUID) {
        persistence.saveChangeListState(state, for: repoId)
    }

    func toggleDarkMode() {
        let isCurrentlyDark: Bool
        switch settings.themeMode {
        case .dark:
            isCurrentlyDark = true
        case .light:
            isCurrentlyDark = false
        case .system:
            let match = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            isCurrentlyDark = (match == .darkAqua)
        }
        setThemeMode(isCurrentlyDark ? .light : .dark)
    }

    func applyAppearance() {
        guard let app = NSApp else { return }
        switch settings.themeMode {
        case .system:
            app.appearance = nil
        case .light:
            app.appearance = NSAppearance(named: .aqua)
        case .dark:
            app.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: - Computed Summaries & Worktree Hierarchy (Scheme A)

    var topLevelRepositories: [SavedRepository] {
        repositories.filter { $0.parentRepositoryId == nil }
    }

    func childWorktrees(for parentId: UUID) -> [SavedRepository] {
        repositories.filter { $0.parentRepositoryId == parentId }
    }

    var selectedRepository: SavedRepository? {
        guard case let .repository(id) = activeSession.selectedDestination else { return nil }
        return repositories.first { $0.id == id }
    }

    var overview: RepositoryOverview {
        RepositoryOverview(repositories: repositories, summaries: statusSummaries,
                           filter: activeFilter, search: searchText)
    }

    var dirtyCount: Int { overview.dirty }
    var unpushedCount: Int { overview.unpushed }
    var missingCount: Int { overview.missing }
    var filteredRepositories: [SavedRepository] { overview.visible }

    func repositories(in groupId: UUID?) -> [SavedRepository] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return topLevelRepositories.filter { repo in
            guard repo.groupId == groupId else { return false }
            if query.isEmpty { return true }
            return repo.name.lowercased().contains(query) || repo.path.lowercased().contains(query)
        }
    }

    func count(for filter: RepoFilter) -> Int { overview.count(for: filter) }

    // MARK: - Persistence

    func saveCatalog() {
        persistence.saveCatalog(PersistedRepoCatalog(
            groups: groups,
            repositories: repositories,
            openTabRepoIds: primarySession.openTabRepoIds,
            pinnedTabRepoIds: Array(primarySession.pinnedTabRepoIds)
        ))
    }

    func saveSettings() {
        persistence.saveSettings(settings)
        syncWatchersWithSettings()
    }

    private func syncWatchersWithSettings() {
        for model in workspaceCache.values {
            if settings.autoRefreshEnabled {
                model.startWatchingIfNeeded()
            } else {
                model.stopFileWatcher()
            }
        }
    }

    // MARK: - Toast

    func showToast(_ message: String, isError: Bool = false) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            toast = ToastItem(message: message, isError: isError)
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 4.0 : 2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.toast = nil
            }
        }
    }

    // MARK: - Bootstrap & Refresh

    func bootstrap() async {
        applyAppearance()
        await refreshAllStatuses()
        if !topLevelRepositories.isEmpty && globalStats == nil {
            await loadGlobalStats()
        }
        if settings.autoCheckUpdates,
           NSApp != nil,
           ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.settings.autoCheckUpdates else { return }
                await self.checkForUpdates(manual: false, openSheet: false)
            }
        }
    }

    // MARK: - App Updates

    func bringPrimaryWindowToFront() {
        if let window = windowRegistry[primarySession.id]?.window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp?.activate(ignoringOtherApps: true)
    }

    func checkForUpdates(manual: Bool, openSheet: Bool = true) async {
        if manual && openSheet {
            updater.showUpdateSheet = true
        }
        await updater.checkForUpdates(
            manual: manual,
            skippedVersion: settings.skippedUpdateVersion
        )
    }

    func skipUpdateVersion(_ version: String) {
        settings.skippedUpdateVersion = version
        saveSettings()
        updater.clearBadgeAfterSkipping()
    }

    func setAutoCheckUpdates(_ enabled: Bool) {
        settings.autoCheckUpdates = enabled
        saveSettings()
    }

    func refreshAllStatuses(manual: Bool = false) async {
        if manual {
            guard !isManuallyRefreshingStatuses else { return }
            isManuallyRefreshingStatuses = true
        }
        defer { if manual { isManuallyRefreshingStatuses = false } }

        let snapshot = repositories
        // A click during startup can share the scan. An import changes the
        // snapshot, so the previous scan must no longer publish its results.
        if let running = statusRefresh, running.snapshot == snapshot {
            await running.task.value
            return
        }
        statusRefresh?.task.cancel()
        let task = Task { await scanStatuses(in: snapshot) }
        statusRefresh = (snapshot, task)
        await task.value
        if !task.isCancelled { statusRefresh = nil }
    }

    private func scanStatuses(in snapshot: [SavedRepository]) async {
        let maxConcurrency = 6
        // Show results while slower repositories are still scanning. Limit the
        // number of sidebar invalidations, including on very large catalogs.
        let batchSize = max(6, (snapshot.count + 3) / 4)
        var batch: [(SavedRepository, RepositoryStatusSummary, ContinuousClock.Instant)] = []
        await withTaskGroup(of: (SavedRepository, RepositoryStatusSummary, ContinuousClock.Instant).self) { group in
            var iterator = snapshot.makeIterator()
            func enqueueNext() {
                guard !group.isCancelled, let repo = iterator.next() else { return }
                group.addTask {
                    let readAt = ContinuousClock.now
                    return (repo, await GitService.statusSummary(at: repo.path), readAt)
                }
            }
            for _ in 0..<min(maxConcurrency, snapshot.count) { enqueueNext() }
            for await result in group {
                guard !Task.isCancelled else { return }
                enqueueNext()
                batch.append(result)
                if batch.count >= batchSize {
                    applyStatusBatch(batch)
                    batch.removeAll(keepingCapacity: true)
                }
            }
        }
        guard !Task.isCancelled else { return }
        if !batch.isEmpty || snapshot.isEmpty { applyStatusBatch(batch) }
    }

    private func applyStatusBatch(_ results: [(SavedRepository, RepositoryStatusSummary, ContinuousClock.Instant)]) {
        let paths = Dictionary(repositories.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
        var updated = statusSummaries.filter { paths[$0.key] != nil }
        statusReadTimes = statusReadTimes.filter { paths[$0.key] != nil }
        for (repo, summary, readAt) in results where paths[repo.id] == repo.path {
            if let latest = statusReadTimes[repo.id], latest >= readAt { continue }
            statusReadTimes[repo.id] = readAt
            updated[repo.id] = summary
        }
        if statusSummaries != updated { statusSummaries = updated }
    }

    func applyStatus(_ summary: RepositoryStatusSummary, for repo: SavedRepository, readAt: ContinuousClock.Instant) {
        guard repositories.contains(where: { $0.id == repo.id && $0.path == repo.path }) else { return }
        if let latest = statusReadTimes[repo.id], latest >= readAt { return }
        statusReadTimes[repo.id] = readAt
        if statusSummaries[repo.id] != summary { statusSummaries[repo.id] = summary }
    }

    func refreshStatus(for repoId: UUID) async {
        guard let repo = repositories.first(where: { $0.id == repoId }) else { return }
        let readAt = ContinuousClock.now
        let summary = await GitService.statusSummary(at: repo.path)
        guard !Task.isCancelled else { return }
        applyStatus(summary, for: repo, readAt: readAt)
    }

    func loadGlobalStats(force: Bool = false) async {
        guard !Task.isCancelled else { return }
        if let running = globalStatsRequest {
            // A commit or import can arrive after its repository was scanned.
            if force { globalStatsRefreshPending = true }
            return await running.value
        }
        if !force, globalStats != nil, matchesStatsSources(globalStatsSources) { return }

        // The store owns the scan so closing one view cannot cancel other windows' work.
        let request = Task(priority: .utility) {
            defer { globalStatsRequest = nil }
            while !Task.isCancelled {
                globalStatsRefreshPending = false
                let sources = topLevelRepositories
                let stats = await StatsService.loadGlobalStats(for: sources)
                guard !Task.isCancelled else { return }
                guard !globalStatsRefreshPending, matchesStatsSources(sources) else { continue }
                globalStatsSources = sources
                globalStats = stats
                return
            }
        }
        globalStatsRequest = request
        await request.value
    }

    private func matchesStatsSources(_ sources: [SavedRepository]) -> Bool {
        repositories.lazy.filter { !$0.isLinkedWorktree }.elementsEqual(sources) {
            ($0.id, $0.path, $0.name, $0.accentIndex) == ($1.id, $1.path, $1.name, $1.accentIndex)
        }
    }

    // MARK: - Batch Operations

    func fetchAllRepositories() async {
        let validRepos = topLevelRepositories.filter { statusSummaries[$0.id]?.isMissing != true && GitService.isGitRepository(at: $0.path) }
        guard !validRepos.isEmpty else {
            showToast(L10n.t("没有可抓取的有效仓库", "No valid repositories to fetch"), isError: false)
            return
        }
        isBatchFetching = true
        defer {
            isBatchFetching = false
            batchProgressText = ""
        }

        var successCount = 0
        var failCount = 0
        for (index, repo) in validRepos.enumerated() {
            batchProgressText = L10n.t(
                "正在抓取 \(index + 1)/\(validRepos.count)：\(repo.name)",
                "Fetching \(index + 1)/\(validRepos.count): \(repo.name)"
            )
            do {
                try await GitService.fetch(at: repo.path, prune: true)
                successCount += 1
                await refreshStatus(for: repo.id)
                for child in childWorktrees(for: repo.id) {
                    await refreshStatus(for: child.id)
                }
            } catch {
                failCount += 1
            }
        }

        if failCount == 0 {
            showToast(L10n.t("全部抓取完成，共更新 \(successCount) 个仓库", "Fetched all \(successCount) repositories"))
        } else {
            showToast(L10n.t("抓取完成：成功 \(successCount) 个，失败 \(failCount) 个", "Fetch finished: \(successCount) succeeded, \(failCount) failed"), isError: true)
        }
    }

    func fetchSingleRepository(_ repo: SavedRepository) async {
        do {
            try await GitService.fetch(at: repo.path, prune: true)
            await refreshStatus(for: repo.id)
            if repo.parentRepositoryId == nil {
                for child in childWorktrees(for: repo.id) {
                    await refreshStatus(for: child.id)
                }
            }
            showToast(L10n.t("已抓取 \(repo.name) 的远端更新", "Fetched updates for \(repo.name)"))
        } catch {
            showToast(L10n.t("抓取失败：\(error.localizedDescription)", "Fetch failed: \(error.localizedDescription)"), isError: true)
        }
    }

    func cleanupMissingRepositories() {
        let missingIds = Set(repositories.filter {
            statusSummaries[$0.id]?.isMissing == true || !GitService.isGitRepository(at: $0.path)
        }.map(\.id))
        guard !missingIds.isEmpty else {
            showToast(L10n.t("没有检测到失效仓库", "No missing repositories detected"))
            return
        }
        for repo in repositories where missingIds.contains(repo.id) {
            persistence.deleteRepoIcon(fileName: repo.iconFileName)
        }
        repositories.removeAll { missingIds.contains($0.id) }
        for id in missingIds {
            statusSummaries.removeValue(forKey: id)
            workspaceCache.removeValue(forKey: id)?.stopWatching()
        }
        for session in windowSessions.values {
            session.openTabRepoIds.removeAll { missingIds.contains($0) }
            session.pinnedTabRepoIds.subtract(missingIds)
            session.recentRepoIds.removeAll { missingIds.contains($0) }
            if case let .repository(activeId) = session.selectedDestination, missingIds.contains(activeId) {
                session.selectedDestination = session.openTabRepoIds.first.map { .repository($0) } ?? .dashboard
            }
        }
        saveCatalog()
        showToast(L10n.t("已清理 \(missingIds.count) 个失效仓库记录", "Cleaned up \(missingIds.count) missing repositories"))
    }

    // MARK: - Group & Repository Management

    @discardableResult
    func ensureGroup(named rawName: String, persist: Bool = true) -> RepositoryGroup {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = groups.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return existing
        }
        let group = RepositoryGroup(name: name, isExpanded: true, sortOrder: groups.count)
        groups.append(group)
        if persist { saveCatalog() }
        return group
    }

    func toggleGroupExpanded(_ groupId: UUID) {
        if let idx = groups.firstIndex(where: { $0.id == groupId }) {
            groups[idx].isExpanded.toggle()
            saveCatalog()
        }
    }

    func deleteGroup(_ groupId: UUID) {
        for idx in repositories.indices where repositories[idx].groupId == groupId {
            repositories[idx].groupId = nil
        }
        groups.removeAll { $0.id == groupId }
        saveCatalog()
    }

    private func registerRepositories(
        _ paths: [String], create: (_ inputIndex: Int, _ path: String) -> SavedRepository
    ) async -> (first: SavedRepository?, added: Int) {
        guard !paths.isEmpty else { return (nil, 0) }
        while true {
            let snapshot = repositories
            let plan = await Task.detached(priority: .userInitiated) {
                RepositoryImportPlan(existing: snapshot, requested: paths)
            }.value
            // Another import, move or removal may have finished during disk I/O.
            guard snapshot == repositories else { continue }
            var updated = snapshot
            for addition in plan.additions {
                updated.append(create(addition.inputIndex, addition.path))
            }
            // All new IDs exist before we link children, including child-first batches.
            for relation in plan.relationships {
                let index = relation.index
                let parent = relation.parentIndex.map { updated[$0] }
                updated[index].parentRepositoryId = parent?.id
                if index >= snapshot.count, let parent {
                    if updated[index].groupId == nil { updated[index].groupId = parent.groupId }
                    updated[index].accentIndex = parent.accentIndex
                }
            }
            if updated != snapshot {
                let oldRoots = topLevelRepositories.map(\.id)
                repositories = updated
                for index in snapshot.indices where snapshot[index].parentRepositoryId != updated[index].parentRepositoryId {
                    workspaceCache[updated[index].id]?.repository = updated[index]
                }
                saveCatalog()
                if topLevelRepositories.map(\.id) != oldRoots {
                    Task { await loadGlobalStats(force: true) }
                }
            }
            return (plan.firstIndex.map { updated[$0] }, plan.additions.count)
        }
    }

    func addRepository(path: String, name: String? = nil, groupId: UUID? = nil, selectAfter: Bool = false) async {
        let result = await registerRepositories([path]) { _, canonical in
            SavedRepository(name: name ?? (canonical as NSString).lastPathComponent, path: canonical, groupId: groupId)
        }
        guard let repo = result.first else { return }
        if result.added > 0 {
            await refreshStatus(for: repo.id)
            showToast(L10n.t("已添加仓库 \(repo.name)", "Added repository \(repo.name)"))
        } else {
            showToast(L10n.t("仓库 \(repo.name) 已在列表中", "\(repo.name) is already in the list"))
        }
        if selectAfter { openRepository(repo.id) }
    }

    func addLocalRepositoryPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.t("添加仓库", "Add Repository")
        panel.message = L10n.t("请选择一个或多个本地 Git 仓库目录", "Select one or more local Git repository directories")

        guard panel.runModal() == .OK else { return }
        let paths = panel.urls.map(\.path)
        Task {
            let valid = await Task.detached(priority: .userInitiated) {
                paths.filter { GitService.isGitRepository(at: $0) }
            }.value
            if valid.isEmpty {
                showToast(L10n.t("所选目录不是有效的 Git 仓库（缺少 .git）", "Selected directory is not a valid Git repository (missing .git)"), isError: true)
            } else if paths.count == 1, let path = valid.first {
                await addRepository(path: path, selectAfter: true)
            } else {
                await importRepositories(valid.map {
                    SourcetreeImportItem(name: ($0 as NSString).lastPathComponent, path: $0, groupName: nil, existsOnDisk: true)
                })
            }
        }
    }

    func initNewRepositoryPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.t("初始化仓库", "Initialize")
        panel.message = L10n.t("选择或新建一个目录以初始化 Git 仓库", "Choose or create a directory to initialize a Git repository")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await GitService.initRepository(at: url.path)
                await addRepository(path: url.path, selectAfter: true)
                showToast(L10n.t("已初始化新仓库 \(url.lastPathComponent)", "Initialized repository \(url.lastPathComponent)"))
            } catch {
                showToast(L10n.t("初始化失败：\(error.localizedDescription)", "Initialization failed: \(error.localizedDescription)"), isError: true)
            }
        }
    }

    func importRepositories(_ items: [SourcetreeImportItem]) async {
        let result = await registerRepositories(items.map(\.path)) { offset, canonical in
            let item = items[offset]
            var groupId: UUID?
            if let groupName = item.groupName, !groupName.isEmpty {
                groupId = ensureGroup(named: groupName, persist: false).id
            }
            return SavedRepository(name: item.name, path: canonical, groupId: groupId)
        }

        let addedCount = result.added
        if addedCount > 0 {
            await refreshAllStatuses()
            showToast(L10n.t("成功导入 \(addedCount) 个仓库", "Imported \(addedCount) repositories"))
        } else {
            showToast(L10n.t("没有新的仓库需要导入", "No new repositories to import"))
        }
    }

    // MARK: - Worktree Lifecycle (Scheme A)

    @discardableResult
    func openWorktree(_ worktree: GitWorktree, from sourceRepo: SavedRepository, inNewWindow: Bool = false) async -> UUID? {
        let result = await registerRepositories([worktree.path]) { _, canonical in
            let source = repositories.first { $0.id == sourceRepo.id } ?? sourceRepo
            if worktree.isMain {
                return SavedRepository(
                    name: worktree.directoryName,
                    path: canonical,
                    groupId: source.groupId,
                    accentIndex: source.accentIndex
                )
            }
            let parentId = source.parentRepositoryId ?? source.id
            let parentRepo = repositories.first(where: { $0.id == parentId }) ?? source
            let displayName: String
            if let branch = worktree.branch, !branch.isEmpty {
                displayName = "\(parentRepo.name) · \(branch)"
            } else {
                displayName = worktree.directoryName
            }
            return SavedRepository(
                name: displayName,
                path: canonical,
                groupId: parentRepo.groupId,
                accentIndex: parentRepo.accentIndex,
                parentRepositoryId: parentRepo.id
            )
        }

        guard let repo = result.first else { return nil }
        if result.added > 0 { await refreshStatus(for: repo.id) }
        if inNewWindow {
            return openNewWindow(with: repo.id)
        }
        openRepository(repo.id)
        return nil
    }

    private func changedWorktreeIndex(atPath path: String) -> Int? {
        if let exact = repositories.firstIndex(where: { $0.path == path }) { return exact }
        // Git already moved or removed the directory. Resolving the whole path now
        // misses dangling catalog symlinks and even aliases of the parent directory.
        func key(_ raw: String) -> String {
            var url = URL(fileURLWithPath: raw)
            if let link = try? FileManager.default.destinationOfSymbolicLink(atPath: raw) {
                url = URL(fileURLWithPath: link, relativeTo: url.deletingLastPathComponent()).absoluteURL
            }
            let parent = WorktreePathHelper.canonicalPath(url.deletingLastPathComponent().path)
            return (parent as NSString).appendingPathComponent(url.lastPathComponent)
        }
        let target = key(path)
        return repositories.firstIndex { key($0.path) == target }
    }

    func updateWorktreePath(from oldPath: String, to newPath: String) {
        guard let idx = changedWorktreeIndex(atPath: oldPath) else { return }
        repositories[idx].path = WorktreePathHelper.canonicalPath(newPath)
        let repoId = repositories[idx].id
        if let model = workspaceCache[repoId] {
            model.stopWatching()
            model.repository = repositories[idx]
            model.startWatchingIfNeeded()
        }
        saveCatalog()
        Task { await refreshStatus(for: repoId) }
    }

    func removeLinkedWorktreeRecord(atPath path: String, fallbackMainPath: String?) {
        guard let index = changedWorktreeIndex(atPath: path) else { return }
        let repo = repositories[index]
        // A linked checkout may represent the entire group when the main checkout
        // was never imported. Don't evict a live project on a stale prune callback.
        guard !GitService.isGitRepository(at: repo.path) else { return }
        let children = repositories.indices.filter { repositories[$0].parentRepositoryId == repo.id }

        let fallbackId: UUID? = {
            if let fallbackMainPath {
                let fallbackCanonical = WorktreePathHelper.canonicalPath(fallbackMainPath)
                if let match = repositories.first(where: {
                    $0.id != repo.id && WorktreePathHelper.canonicalPath($0.path) == fallbackCanonical
                }) {
                    return match.id
                }
            }
            if let parentId = repo.parentRepositoryId,
               repositories.contains(where: { $0.id == parentId }) {
                return parentId
            }
            let successor = children.min { repositories[$0].path < repositories[$1].path }
            return successor.map { repositories[$0].id }
        }()

        for child in children {
            let id = repositories[child].id
            repositories[child].parentRepositoryId = id == fallbackId ? nil : fallbackId
            workspaceCache[id]?.repository = repositories[child]
        }
        persistence.deleteRepoIcon(fileName: repo.iconFileName)
        persistence.deleteChangeListState(for: repo.id)
        repositories.removeAll { $0.id == repo.id }
        statusSummaries.removeValue(forKey: repo.id)
        workspaceCache.removeValue(forKey: repo.id)?.stopWatching()

        let sessionsSnapshot = Array(windowSessions.values)
        for session in sessionsSnapshot {
            session.openTabRepoIds.removeAll { $0 == repo.id }
            session.pinnedTabRepoIds.remove(repo.id)
            session.recentRepoIds.removeAll { $0 == repo.id }
            if case let .repository(activeId) = session.selectedDestination, activeId == repo.id {
                if let fallbackId {
                    session.selectedDestination = .repository(fallbackId)
                } else if let first = session.openTabRepoIds.first {
                    session.selectedDestination = .repository(first)
                } else if !session.isPrimary {
                    closeWindow(for: session.id)
                } else {
                    session.selectedDestination = .dashboard
                }
            }
        }
        saveCatalog()
        if !repo.isLinkedWorktree {
            Task { await loadGlobalStats(force: true) }
        }
    }

    /// Linked checkouts share the same worktree list, but not the current checkout or file status.
    func syncWorktrees(_ list: [GitWorktree], readAt: ContinuousClock.Instant, from source: RepositoryWorkspaceModel) {
        guard let mainPath = list.first(where: \.isMain)?.path else { return }
        for model in workspaceCache.values where model !== source && model.mainWorktree?.path == mainPath {
            model.applyWorktreeList(list, readAt: readAt)
        }
    }

    func branchRenamed(_ branch: GitBranch, to newName: String, in source: RepositoryWorkspaceModel) {
        // Only update the default tab label created by openWorktree. Preserve custom names.
        if branch.isCurrent,
           let index = repositories.firstIndex(where: { $0.id == source.repository.id && $0.path == source.repository.path }),
           let parentID = repositories[index].parentRepositoryId,
           let parent = repositories.first(where: { $0.id == parentID }),
           repositories[index].name == "\(parent.name) · \(branch.shortName)" {
            repositories[index].name = "\(parent.name) · \(newName)"
            source.repository = repositories[index]
            saveCatalog()
        }
        sharedBranchesChanged(in: source)
    }

    func sharedBranchesChanged(in source: RepositoryWorkspaceModel) {
        guard let mainPath = source.mainWorktree?.path else { return }
        for model in workspaceCache.values where model !== source && model.mainWorktree?.path == mainPath {
            Task { [weak model] in await model?.sharedBranchChanged() }
        }
    }

    func refreshWorktreesIfCached(atPath path: String) async {
        let targetCanonical = WorktreePathHelper.canonicalPath(path)
        guard let repo = repositories.first(where: { WorktreePathHelper.canonicalPath($0.path) == targetCanonical }),
              let model = workspaceCache[repo.id] else {
            return
        }
        await model.loadBranchesAndMeta(force: true)
    }

    func removeRepository(_ repoId: UUID) {
        let target = repositories.first(where: { $0.id == repoId })
        var idsToRemove: Set<UUID> = [repoId]
        if target?.parentRepositoryId == nil {
            for child in childWorktrees(for: repoId) {
                idsToRemove.insert(child.id)
            }
        }

        for repo in repositories where idsToRemove.contains(repo.id) {
            persistence.deleteRepoIcon(fileName: repo.iconFileName)
        }
        for id in idsToRemove {
            persistence.deleteChangeListState(for: id)
            statusSummaries.removeValue(forKey: id)
            workspaceCache.removeValue(forKey: id)?.stopWatching()
        }
        repositories.removeAll { idsToRemove.contains($0.id) }

        for session in windowSessions.values {
            session.openTabRepoIds.removeAll { idsToRemove.contains($0) }
            session.pinnedTabRepoIds.subtract(idsToRemove)
            session.recentRepoIds.removeAll { idsToRemove.contains($0) }
            if case let .repository(activeId) = session.selectedDestination, idsToRemove.contains(activeId) {
                session.selectedDestination = session.openTabRepoIds.first.map { .repository($0) } ?? .dashboard
            }
        }
        saveCatalog()
        showToast(L10n.t("已从列表移除（不会删除本地文件）", "Removed from list (local files kept)"))
    }

    func togglePin(_ repoId: UUID) {
        if let idx = repositories.firstIndex(where: { $0.id == repoId }) {
            repositories[idx].isPinned.toggle()
            saveCatalog()
        }
    }

    // MARK: - Custom Repository Icons

    func iconPath(for repo: SavedRepository) -> String? {
        if let own = persistence.iconPath(for: repo.iconFileName) {
            return own
        }
        if let parentId = repo.parentRepositoryId {
            return iconPath(forRepoId: parentId)
        }
        return nil
    }

    func iconPath(forRepoId repoId: UUID) -> String? {
        guard let repo = repositories.first(where: { $0.id == repoId }) else { return nil }
        return iconPath(for: repo)
    }

    func setRepositoryIcon(for repoId: UUID, from sourceURL: URL) {
        guard let idx = repositories.firstIndex(where: { $0.id == repoId }) else { return }
        let repo = repositories[idx]
        do {
            let newFileName = try persistence.saveRepoIcon(
                from: sourceURL,
                for: repoId,
                replacing: repo.iconFileName
            )
            repositories[idx].iconFileName = newFileName
            workspaceCache[repoId]?.repository = repositories[idx]
            saveCatalog()
            showToast(L10n.t("已更新「\(repo.name)」的项目图标", "Updated icon for \"\(repo.name)\""))
        } catch {
            showToast(L10n.t("设置图标失败：\(error.localizedDescription)", "Failed to set icon: \(error.localizedDescription)"), isError: true)
        }
    }

    func resetRepositoryIcon(for repoId: UUID) {
        guard let idx = repositories.firstIndex(where: { $0.id == repoId }) else { return }
        let repo = repositories[idx]
        guard repo.iconFileName != nil else { return }
        persistence.deleteRepoIcon(fileName: repo.iconFileName)
        repositories[idx].iconFileName = nil
        workspaceCache[repoId]?.repository = repositories[idx]
        saveCatalog()
        showToast(L10n.t("已恢复「\(repo.name)」的默认图标", "Reset icon for \"\(repo.name)\""))
    }

    func chooseRepositoryIconPanel(for repoId: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image, .icns]
        panel.prompt = L10n.t("设为图标", "Set Icon")
        panel.message = L10n.t("请选择一张图片作为项目图标（建议正方形）", "Choose an image to use as the project icon (square recommended)")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        setRepositoryIcon(for: repoId, from: url)
    }

    func renameGroup(_ groupId: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups[idx].name = trimmed
        saveCatalog()
    }

    func moveRepository(_ repoId: UUID, toGroup groupId: UUID?) {
        moveRepository(repoId, toGroup: groupId, before: nil, pin: false)
    }

    func moveRepository(_ repoId: UUID, toGroup groupId: UUID?, before targetRepoId: UUID? = nil, pin: Bool = false) {
        guard let sourceIdx = repositories.firstIndex(where: { $0.id == repoId }) else { return }
        let previousGroupId = repositories[sourceIdx].groupId
        let previousPinned = repositories[sourceIdx].isPinned

        var moving = repositories[sourceIdx]
        moving.groupId = groupId
        moving.isPinned = pin

        if let targetRepoId, targetRepoId != repoId, let targetIdx = repositories.firstIndex(where: { $0.id == targetRepoId }) {
            repositories.remove(at: sourceIdx)
            let insertionIdx = sourceIdx < targetIdx ? targetIdx - 1 : targetIdx
            repositories.insert(moving, at: max(0, min(insertionIdx, repositories.count)))
        } else {
            repositories[sourceIdx] = moving
        }

        if let groupId, let groupIdx = groups.firstIndex(where: { $0.id == groupId }), !groups[groupIdx].isExpanded {
            groups[groupIdx].isExpanded = true
        }

        if moving.parentRepositoryId == nil {
            for idx in repositories.indices where repositories[idx].parentRepositoryId == repoId {
                repositories[idx].groupId = groupId
            }
        }

        saveCatalog()

        if previousGroupId != groupId || previousPinned != pin {
            if pin {
                showToast(L10n.t("已将「\(moving.name)」置顶", "Pinned \"\(moving.name)\""))
            } else if let groupId, let groupName = groups.first(where: { $0.id == groupId })?.name {
                showToast(L10n.t("已移动「\(moving.name)」到「\(groupName)」", "Moved \"\(moving.name)\" to \"\(groupName)\""))
            } else {
                showToast(L10n.t("已将「\(moving.name)」移至未分组", "Moved \"\(moving.name)\" to Ungrouped"))
            }
        }
    }

    // MARK: - External Actions

    func openInFinder(_ repo: SavedRepository) {
        guard FileManager.default.fileExists(atPath: repo.path) else {
            showToast(L10n.t("本地目录不存在：\(repo.path)", "Directory does not exist: \(repo.path)"), isError: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.path)])
    }

    func openInTerminal(_ repo: SavedRepository) {
        guard FileManager.default.fileExists(atPath: repo.path) else {
            showToast(L10n.t("本地目录不存在：\(repo.path)", "Directory does not exist: \(repo.path)"), isError: true)
            return
        }
        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([URL(fileURLWithPath: repo.path)], withApplicationAt: terminalURL, configuration: config)
    }

    func openRemoteInBrowser(_ repo: SavedRepository) {
        guard let remoteRaw = statusSummaries[repo.id]?.remoteURL,
              let webURL = GitService.convertRemoteToWebURL(remoteRaw) else {
            showToast(L10n.t("未检测到可用的远端 HTTP 地址", "No valid remote HTTP URL detected"), isError: true)
            return
        }
        NSWorkspace.shared.open(webURL)
    }
}
