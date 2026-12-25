import AppKit
import SwiftUI

struct MainView: View {
    let session: WindowSession
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appLanguage) private var lang
    @State private var sidebarWidth: CGFloat?
    @State private var titlebarHeight: CGFloat = 52
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var bindableStore = store
        @Bindable var bindableSession = session
        @Bindable var bindableUpdater = store.updater
        let isGlobal = session.selectedDestination == .dashboard || session.selectedDestination == .globalStats

        ZStack {
            AppWindowBackground(style: store.settings.backgroundStyle)

            GeometryReader { windowGeo in
                let totalWidth = max(1, windowGeo.size.width)
                let totalHeight = max(1, windowGeo.size.height)
                let effectiveSidebarWidth: CGFloat = session.isSidebarVisible
                    ? WorkspaceLayoutMetrics.effectiveSidebarWidth(
                        preferredWidth: sidebarWidth ?? 256,
                        windowWidth: totalWidth
                    )
                    : 0
                let rightPaneWidth = max(0, totalWidth - effectiveSidebarWidth)

                HStack(spacing: 0) {
                    if session.isSidebarVisible {
                        SidebarView(titlebarHeight: titlebarHeight)
                            .frame(width: effectiveSidebarWidth, height: totalHeight)
                            .clipped()
                            .overlay(alignment: .trailing) {
                                HorizontalResizeHandle(
                                    onDrag: { resizeSidebar(from: effectiveSidebarWidth, by: $0, in: totalWidth) },
                                    onEnd: { resizeSidebar(from: effectiveSidebarWidth, by: $0, in: totalWidth) },
                                    onReset: { sidebarWidth = nil }
                                )
                                .frame(width: 10)
                                .help(lang.t("拖动调整仓库栏宽度，双击复原", "Drag to resize the sidebar. Double-click to reset."))
                                .offset(x: 5)
                            }
                            .zIndex(5)
                    }

                    VStack(spacing: 0) {
                        Group {
                            if session.openTabRepoIds.isEmpty {
                                TitlebarDragZoomArea().frame(height: titlebarHeight)
                            } else {
                                ActiveRepoTabBar(titlebarHeight: titlebarHeight)
                            }
                        }
                        .zIndex(1)

                        ZStack {
                            Group {
                                switch session.selectedDestination {
                                case .dashboard:
                                    GlobalDashboardView()
                                case .globalStats:
                                    StatsDashboardView(mode: .global)
                                case let .repository(id):
                                    if let repo = store.repositories.first(where: { $0.id == id }) {
                                        WorkspaceStack(selected: repo, session: session)
                                    } else {
                                        GlobalDashboardView()
                                    }
                                }
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)

                            if isGlobal && !session.isSidebarVisible {
                                VStack {
                                    Spacer()
                                    FloatingGlassDock(selection: $bindableSession.selectedDestination) {
                                        store.addLocalRepositoryPanel()
                                    }
                                    .padding(.bottom, 18)
                                }
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        .clipped()
                        .contentShape(Rectangle())
                        // At the exact titlebar boundary AppKit can extend the global
                        // scroll view over the tabs, including their mouse targets.
                        .padding(.top, isGlobal ? 1 : 0)
                    }
                    .frame(width: rightPaneWidth, height: totalHeight)
                    .clipped()
                }
                .frame(width: totalWidth, height: totalHeight, alignment: .leading)
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 6) {
                        GlassCircleIconButton(
                            symbol: "sidebar.left", size: 28, iconSize: 12.5, useCardSurface: true,
                            help: session.isSidebarVisible
                                ? lang.t("收起侧边栏 (⌘\\)", "Hide Sidebar (⌘\\)")
                                : lang.t("展开侧边栏 (⌘\\)", "Show Sidebar (⌘\\)")
                        ) {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                                session.isSidebarVisible.toggle()
                            }
                        }
                        GlassCircleIconButton(
                            symbol: "gearshape", size: 28, iconSize: 12.5, useCardSurface: true,
                            help: lang.t("设置 (⌘,)", "Settings (⌘,)")
                        ) {
                            openWindow(id: "settings-window")
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    }
                    .frame(height: titlebarHeight)
                    .padding(.leading, 82)
                }
            }
            .ignoresSafeArea(edges: .top)

            if let drag = store.activeTabDrag,
               drag.hoveredTargetSessionId == session.id,
               drag.sourceSessionId != session.id {
                let draggedName = store.repositories.first(where: { $0.id == drag.repoId })?.name ?? lang.t("仓库", "Repository")
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(hex: 0x3B82F6), lineWidth: 2.5)
                    .padding(3)
                    .overlay(alignment: .top) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.to.line.compact")
                                .font(.system(size: 11, weight: .bold))
                            Text(lang.t("松手将「\(draggedName)」移入此窗口", "Drop to move \"\(draggedName)\" into this window"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color(hex: 0x3B82F6), in: Capsule(style: .continuous))
                        .shadow(color: Color(hex: 0x3B82F6).opacity(0.35), radius: 10, x: 0, y: 4)
                        .padding(.top, 52)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .zIndex(25)
            }

            if session.showQuickSwitcher {
                QuickSwitcherOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .zIndex(20)
            }

            if session.isPrimary, let toast = store.toast {
                VStack {
                    ToastOverlay(toast: toast)
                        .padding(.top, 16)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
                .zIndex(30)
            }
        }
        .background(WindowAccessor(sessionId: session.id, store: store))
        // Let AppKit inset the traffic lights for a unified toolbar. The interactive
        // controls stay in the shared tab row, including when the sidebar is hidden.
        .toolbar {
            ToolbarItem(placement: .principal) {
                Spacer().frame(width: 0, height: 0)
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { height in
            if (44...60).contains(height) { titlebarHeight = height }
        }
        .sheet(isPresented: session.isPrimary ? $bindableStore.showCloneSheet : .constant(false)) {
            CloneRepoSheet()
        }
        .sheet(isPresented: session.isPrimary ? $bindableStore.showScanSheet : .constant(false)) {
            ScanReposSheet()
        }
        .sheet(isPresented: session.isPrimary ? $bindableStore.showSourcetreeImportSheet : .constant(false)) {
            SourcetreeImportSheet()
        }
        .sheet(isPresented: session.isPrimary ? $bindableStore.showNewGroupSheet : .constant(false)) {
            NewGroupSheet()
        }
        .sheet(
            isPresented: session.isPrimary ? $bindableUpdater.showUpdateSheet : .constant(false),
            onDismiss: { store.updater.updateSheetDidDismiss() }
        ) {
            UpdateSheet()
        }
        .task {
            if session.isPrimary {
                await store.bootstrap()
            }
        }
        .onDisappear {
            if !session.isPrimary {
                store.unregisterSecondarySession(session.id)
            }
        }
    }

    private func resizeSidebar(from base: CGFloat, by delta: CGFloat, in windowWidth: CGFloat) {
        let width = WorkspaceLayoutMetrics.effectiveSidebarWidth(preferredWidth: base + delta, windowWidth: windowWidth)
        if width != sidebarWidth { sidebarWidth = width }
    }
}

// Keep a small working set per window. Switching through three or four tabs
// should not rebuild a history table and diff on every click. Restoring a tab
// strip must never mount repositories that haven't actually been displayed.
struct WorkspaceStack: View {
    static let capacity = 4
    let selected: SavedRepository
    let session: WindowSession
    @Environment(AppStore.self) private var store
    // Record the order after each presentation. Updating this bookkeeping
    // alone must not trigger a second workspace layout in the same frame.
    private final class Visits { var ids: [UUID] = [] }
    @State private var visits = Visits()

    var body: some View {
        let ids = Self.mountedIDs(selected.id, recent: visits.ids, open: session.openTabRepoIds)
        ZStack {
            // Keep sibling order stable when the most recent tab changes.
            ForEach(ids.sorted(), id: \.self) { id in
                if let repo = store.repositories.first(where: { $0.id == id }) {
                    let active = selected.id == id
                    RepositoryWorkspaceView(model: store.workspaceModel(for: repo))
                        .equatable()
                        .environment(\.workspaceIsActive, active)
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                        .opacity(active ? 1 : 0)
                        .animation(nil, value: active)
                        .zIndex(active ? 1 : 0)
                        .transition(.identity)
                }
            }
        }
        .onChange(of: ids, initial: true) { _, ids in visits.ids = ids }
    }

    static func mountedIDs(_ selected: UUID, recent: [UUID], open: [UUID]) -> [UUID] {
        var ids = [selected]
        for id in recent where open.contains(id) && !ids.contains(id) {
            ids.append(id)
            if ids.count == capacity { break }
        }
        return ids
    }
}

private final class WindowAccessorNSView: NSView {
    var onWindowAttached: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            onWindowAttached?(window)
        }
    }
}

private struct WindowAccessor: NSViewRepresentable {
    let sessionId: UUID
    let store: AppStore

    func makeNSView(context: Context) -> WindowAccessorNSView {
        let view = WindowAccessorNSView()
        view.onWindowAttached = { window in
            store.registerWindow(window, for: sessionId)
        }
        DispatchQueue.main.async {
            if let window = view.window {
                store.registerWindow(window, for: sessionId)
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowAccessorNSView, context: Context) {
        nsView.onWindowAttached = { window in
            store.registerWindow(window, for: sessionId)
        }
        DispatchQueue.main.async {
            if let window = nsView.window {
                store.registerWindow(window, for: sessionId)
            }
        }
    }
}
