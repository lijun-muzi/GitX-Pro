import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

private let wheelStep: CGFloat = 36

enum TabDragPayload {
    private static let prefix = "gitx-tab:"

    static func encode(sessionId: UUID, repoId: UUID) -> String {
        "\(prefix)\(sessionId.uuidString):\(repoId.uuidString)"
    }

    static func decode(_ raw: String) -> (sourceSessionId: UUID?, repoId: UUID)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(prefix) {
            let body = String(trimmed.dropFirst(prefix.count))
            let parts = body.split(separator: ":").map(String.init)
            if parts.count == 2, let sourceId = UUID(uuidString: parts[0]), let repoId = UUID(uuidString: parts[1]) {
                return (sourceId, repoId)
            }
            return nil
        }
        if let repoId = UUID(uuidString: trimmed) {
            return (nil, repoId)
        }
        return nil
    }
}

struct ActiveRepoTabBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let titlebarHeight: CGFloat
    @Environment(AppStore.self) private var store
    @Environment(WindowSession.self) private var session
    @Environment(\.openWindow) private var openWindow

    @State private var dropTargetTabId: UUID?
    @State private var isDropTargetedEnd = false
    @State private var isScrollingTabs = false
    @State private var compactSwitcher = false
    @Namespace private var tabSpace
    @State private var tabFrames: [UUID: CGRect] = [:]
    @State private var pressedTab: UUID?
    @State private var tabStripOverflows = false
    @State private var visibleTabs: Set<UUID> = []

    private var selectedFrame: CGRect? {
        guard case let .repository(id) = session.selectedDestination else { return nil }
        return tabFrames[id]
    }

    private var isCustomDragAppendingAtEnd: Bool {
        guard let drag = store.activeTabDrag,
              drag.hoveredTargetSessionId == session.id,
              drag.hoveredInsertBeforeRepoId == nil,
              !drag.willTearOffToNewWindow else {
            return false
        }
        // Only highlight trailing bar when dragging from another window or moving an existing tab
        return true
    }

    var body: some View {
        let lookup = Dictionary(store.repositories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let repos = session.openTabRepoIds.compactMap { lookup[$0] }
        let stripHeight: CGFloat = 40
        HStack(spacing: 8) {
            GeometryReader { scrollGeo in
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            HStack(spacing: 4) {
                                ForEach(repos) { repo in
                                    let isCustomInsertBefore =
                                        store.activeTabDrag?.hoveredTargetSessionId == session.id &&
                                        store.activeTabDrag?.hoveredInsertBeforeRepoId == repo.id &&
                                        store.activeTabDrag?.willTearOffToNewWindow == false &&
                                        store.activeTabDrag?.repoId != repo.id

                                    ActiveRepoTabChip(
                                        repo: repo,
                                        labelFrame: tabFrames[repo.id],
                                        pressedTab: $pressedTab,
                                        summary: store.statusSummaries[repo.id],
                                        isActive: session.selectedDestination == .repository(repo.id),
                                        isPinned: session.pinnedTabRepoIds.contains(repo.id),
                                        isScrolling: isScrollingTabs,
                                        isDropBeforeTarget: dropTargetTabId == repo.id || isCustomInsertBefore,
                                        onTearOff: { repoId, screenPoint in
                                            if let newId = store.detachTabToNewWindow(repoId, from: session.id, screenPoint: screenPoint) {
                                                openWindow(id: "workspace-window", value: newId)
                                            }
                                        }
                                    )
                                    .scrollTransition(.interactive.threshold(.visible(0.55)), axis: .horizontal) { tab, phase in
                                        tab.opacity(phase.isIdentity ? 1 : 0)
                                    }
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .named(tabSpace))
                                    } action: { rect in
                                        tabFrames[repo.id] = rect
                                    }
                                    .onScrollVisibilityChange(threshold: 0.999) { visible in
                                        if visible { visibleTabs.insert(repo.id) }
                                        else { visibleTabs.remove(repo.id) }
                                    }
                                    .onDisappear {
                                        tabFrames[repo.id] = nil
                                        visibleTabs.remove(repo.id)
                                    }
                                    .id(repo.id)
                                }
                            }
                            .navigationHighlight(session.selectedDestination, in: tabSpace, frame: selectedFrame,
                                                 press: pressedTab.flatMap { tabFrames[$0] },
                                                 travel: LensMotion.tabTravel)
                            .glassTrack(visible: !repos.isEmpty)
                            .background(TabBarHoverLockOverlay())

                            // Trailing indicator marker when appending at the end
                            Color.clear
                                .frame(width: 12, height: 28)
                                .overlay(alignment: .leading) {
                                    if isDropTargetedEnd || isCustomDragAppendingAtEnd {
                                        Capsule()
                                            .fill(Color(hex: 0x3B82F6))
                                            .frame(width: 2.5, height: 18)
                                            .padding(.leading, 2)
                                    }
                                }

                            TitlebarDragZoomArea()
                                .frame(minWidth: 0, maxWidth: .infinity, minHeight: stripHeight, maxHeight: stripHeight)
                        }
                        .frame(minWidth: max(0, scrollGeo.size.width), minHeight: stripHeight, alignment: .leading)
                    }
                    .scrollClipDisabled()
                    .frame(height: stripHeight)
                    .clipShape(RoundedRectangle(cornerRadius: stripHeight / 2)
                        .inset(by: !tabStripOverflows ? -7 : 0))
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentSize.width > geometry.containerSize.width + 0.5
                    } action: { _, overflows in
                        tabStripOverflows = overflows
                    }
                    .contentShape(Rectangle())
                    .onScrollPhaseChange { _, newPhase in
                        let scrolling = (newPhase != .idle)
                        if isScrollingTabs != scrolling {
                            isScrollingTabs = scrolling
                        }
                    }
                    .onChange(of: session.selectedDestination) { _, newDest in
                        guard case let .repository(id) = newDest,
                              (tabStripOverflows && !visibleTabs.contains(id)) || tabFrames[id] == nil else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                            proxy.scrollTo(id)
                        }
                    }
                    .onDrop(
                        of: [.plainText],
                        delegate: TabBarDropDelegate(
                            onTargetChange: { targeted in
                                if targeted {
                                    let beforeId = TabDragCoordinator.shared.insertBeforeRepoId(
                                        in: session.id,
                                        at: NSEvent.mouseLocation,
                                        excluding: nil
                                    )
                                    if dropTargetTabId != beforeId {
                                        dropTargetTabId = beforeId
                                    }
                                    isDropTargetedEnd = (beforeId == nil)
                                } else {
                                    dropTargetTabId = nil
                                    isDropTargetedEnd = false
                                }
                            },
                            onUpdate: {
                                let beforeId = TabDragCoordinator.shared.insertBeforeRepoId(
                                    in: session.id,
                                    at: NSEvent.mouseLocation,
                                    excluding: nil
                                )
                                if dropTargetTabId != beforeId {
                                    dropTargetTabId = beforeId
                                }
                                let atEnd = (beforeId == nil)
                                if isDropTargetedEnd != atEnd {
                                    isDropTargetedEnd = atEnd
                                }
                            },
                            onPerformTransfer: { sourceSessionId, repoId in
                                let beforeId = TabDragCoordinator.shared.insertBeforeRepoId(
                                    in: session.id,
                                    at: NSEvent.mouseLocation,
                                    excluding: repoId
                                )
                                dropTargetTabId = nil
                                isDropTargetedEnd = false
                                DispatchQueue.main.async {
                                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                                        store.transferTab(repoId, from: sourceSessionId, to: session.id, before: beforeId)
                                    }
                                }
                            }
                        )
                    )
                }
            }
            .frame(height: stripHeight)

            if repos.count >= 2 {
                PreviousRepoSwitchPill(
                    previousRepo: previousRepository(in: lookup),
                    compact: compactSwitcher,
                    onSwitch: {
                        store.switchToPreviousRepository(in: session)
                    }
                )
            }
        }
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.size.width < 740
        } action: { compactSwitcher = $0 }
        .padding(.leading, session.isSidebarVisible ? 16 : 156)
        .padding(.trailing, 16)
        .frame(height: titlebarHeight)
        .background {
            TitlebarDragZoomArea()
                .overlay(alignment: .bottom) {
                    if isDropTargetedEnd || (store.activeTabDrag?.hoveredTargetSessionId == session.id && store.activeTabDrag?.sourceSessionId != session.id) {
                        Rectangle()
                            .fill(Color(hex: 0x3B82F6).opacity(0.75))
                            .frame(height: 2)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    private func previousRepository(in validLookup: [UUID: SavedRepository]) -> SavedRepository? {
        let currentId: UUID?
        if case let .repository(id) = session.selectedDestination {
            currentId = id
        } else {
            currentId = nil
        }
        guard let prevId = session.recentRepoIds.first(where: { $0 != currentId && validLookup[$0] != nil }) else {
            return nil
        }
        return validLookup[prevId]
    }
}

private struct PreviousRepoSwitchPill: View {
    let previousRepo: SavedRepository?
    let compact: Bool
    let onSwitch: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appLanguage) private var lang
    @State private var isHovered = false

    private var switchLabel: String {
        if let previousRepo {
            return lang.t("切换到 \(previousRepo.name) (⌃Tab)", "Switch to \(previousRepo.name) (⌃Tab)")
        }
        return lang.t("在最近两个项目间快速切换 (⌃Tab)", "Switch between the two most recent repositories (⌃Tab)")
    }

    var body: some View {
        let accent = GlassPalette(scheme: scheme).accent
        Button(action: onSwitch) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovered ? accent : GlassPalette(scheme: scheme).secondary)

                if let previousRepo, !compact {
                    RepoAvatarBadge(
                        size: 16,
                        cornerRadius: 4.5,
                        showShadow: false,
                        imagePath: store.iconPath(for: previousRepo)
                    )
                    Text(previousRepo.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isHovered ? Color.primary : Color.primary.opacity(0.82))
                        .lineLimit(1)
                        .frame(maxWidth: 148, alignment: .leading)
                }

                Text("⌃Tab")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isHovered ? Color.primary.opacity(0.8) : Color.secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(GitXTheme.subtleFill(scheme: scheme), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(GitXTheme.cardBorder(scheme: scheme), lineWidth: 0.8)
                    }
            }
            .padding(.leading, 9)
            .padding(.trailing, 7)
            .frame(height: 30)
            .navigationGlass(in: Capsule(), role: .button)
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(isHovered ? accent.opacity(0.45) : .clear, lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(switchLabel)
        .accessibilityLabel(switchLabel)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { isHovered = $0 }
    }
}

private struct ActiveRepoTabChip: View {
    private struct LabelID: Hashable {
        let title: String
        let icon: String?
        let highlighted: Bool
        let ahead: Int?
        let dirty: Int?
    }

    let repo: SavedRepository
    let labelFrame: CGRect?
    @Binding var pressedTab: UUID?
    let summary: RepositoryStatusSummary?
    let isActive: Bool
    let isPinned: Bool
    let isScrolling: Bool
    let isDropBeforeTarget: Bool
    let onTearOff: (UUID, NSPoint) -> Void

    @Environment(AppStore.self) private var store
    @Environment(WindowSession.self) private var session
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appLanguage) private var lang
    @State private var isHovered = false

    private var accent: Color {
        GlassPalette(scheme: scheme).accent
    }

    private var effectiveHovered: Bool {
        isHovered && !isScrolling
    }

    private var showCloseButton: Bool {
        !isPinned && (effectiveHovered || isActive)
    }

    private var isBeingDragged: Bool {
        store.activeTabDrag?.sourceSessionId == session.id && store.activeTabDrag?.repoId == repo.id
    }

    private func closeTab() {
        guard !session.pinnedTabRepoIds.contains(repo.id) else { return }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
            store.closeTab(repo.id, in: session)
        }
    }

    var body: some View {
        let icon = store.iconPath(for: repo)
        let highlighted = isActive || effectiveHovered
        let labelID = LabelID(title: repo.name, icon: icon, highlighted: highlighted,
                              ahead: summary?.aheadCount, dirty: summary?.totalDirtyCount)
        HStack(spacing: 0) {
            // Draggable & clickable label area (padding lives inside so the entire pill surface intercepts mouseDown)
            HStack(spacing: 6) {
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(accent)
                }

                RepoAvatarBadge(size: 18, cornerRadius: 5, showShadow: false, imagePath: icon)

                if repo.isLinkedWorktree {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x0EA5E9))
                        .help(lang.t("关联工作树", "Linked Worktree"))
                }

                Text(repo.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(highlighted ? Color.primary : GlassPalette(scheme: scheme).secondary)
                    .lineLimit(1)

                if let summary, !summary.isMissing {
                    if summary.aheadCount > 0 {
                        Text("↑\(summary.aheadCount)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(hex: 0x3B82F6))
                    }
                    if summary.totalDirtyCount > 0 {
                        Text("\(summary.totalDirtyCount)")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(GlassPalette(scheme: scheme).secondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.075), in: Capsule())
                    }
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, isPinned ? 10 : 5)
            .padding(.vertical, 6.5)
            .refractableLabel(in: labelFrame, artworkID: labelID)
            .contentShape(Rectangle())
            .overlay {
                TabDragSourceOverlay(
                    sessionId: session.id,
                    repoId: repo.id,
                    previewTitle: repo.name,
                    accentColor: accent,
                    store: store,
                    chipWidth: labelFrame?.width,
                    onMiddleClose: isPinned || isScrolling || session.showQuickSwitcher ? nil : closeTab,
                    onPress: { down in
                        pressedTab = down ? repo.id : nil
                    },
                    onTap: {
                        guard session.selectedDestination != .repository(repo.id) else { return }
                        store.openRepository(repo.id, in: session)
                    },
                    onTearOff: onTearOff
                )
            }

            .actionPointer(isBeingDragged ? .grabActive : .grabIdle)

            if !isPinned {
                Button(action: closeTab) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .background(GitXTheme.subtleFill(scheme: scheme), in: Circle())
                }
                .buttonStyle(.plain)
                .actionPointer()
                .padding(.trailing, 7)
                .opacity(showCloseButton ? 1 : 0)
                .allowsHitTesting(showCloseButton)
                .help(lang.t("关闭标签 (⌘⇧W)", "Close Tab (⌘⇧W)"))
            }
        }
        .opacity(isBeingDragged ? 0.45 : 1.0)
        .overlay(alignment: .leading) {
            if isDropBeforeTarget {
                Capsule()
                    .fill(Color(hex: 0x3B82F6))
                    .frame(width: 2.5, height: 18)
                    .offset(x: -3.5)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering in
            if isScrolling {
                if !hovering && isHovered {
                    isHovered = false
                }
                return
            }
            if isHovered != hovering {
                isHovered = hovering
            }
        }
        .contextMenu {
            Button(lang.t("在新窗口中打开", "Open in New Window")) {
                if let newId = store.detachTabToNewWindow(repo.id, from: session.id) {
                    openWindow(id: "workspace-window", value: newId)
                } else {
                    let newId = store.openNewWindow(with: repo.id)
                    openWindow(id: "workspace-window", value: newId)
                }
            }

            let others = store.otherWindowSessions(excluding: session.id)
            if !others.isEmpty {
                Menu(lang.t("移动到窗口", "Move to Window")) {
                    ForEach(others) { target in
                        Button(target.isPrimary ? lang.t("主窗口 (\(target.displayTitle(in: store.repositories)))", "Main Window (\(target.displayTitle(in: store.repositories)))") : lang.t("窗口：\(target.displayTitle(in: store.repositories))", "Window: \(target.displayTitle(in: store.repositories))")) {
                            store.transferTab(repo.id, from: session.id, to: target.id, before: nil)
                        }
                    }
                }
            }

            Divider()

            Button(isPinned ? lang.t("取消固定标签", "Unpin Tab") : lang.t("固定标签", "Pin Tab")) {
                store.togglePinTab(repo.id, in: session)
            }
            Divider()
            Button(lang.t("关闭标签", "Close Tab")) {
                store.closeTab(repo.id, in: session)
            }
            Button(lang.t("关闭其他标签", "Close Other Tabs")) {
                store.closeOtherTabs(keeping: repo.id, in: session)
            }
            Button(lang.t("关闭全部未固定标签", "Close Unpinned Tabs")) {
                store.closeAllUnpinnedTabs(in: session)
            }
        }
    }
}

// MARK: - AppKit Direct Mouse-Tracking Coordinator (Zero Titlebar Steal & Zero System Drag Hijack)

@MainActor
private final class WeakTabViewBox {
    weak var view: TabDragSourceNSView?

    init(_ view: TabDragSourceNSView) {
        self.view = view
    }
}

@MainActor
private final class TabDragCoordinator {
    static let shared = TabDragCoordinator()

    private var entries: [WeakTabViewBox] = []
    private var hoveredBarsByWindow: [ObjectIdentifier: Set<ObjectIdentifier>] = [:]
    private var activeDragWindows: Set<ObjectIdentifier> = []

    func register(_ view: TabDragSourceNSView) {
        entries.removeAll { $0.view == nil || $0.view === view }
        entries.append(WeakTabViewBox(view))
    }

    func unregister(_ view: TabDragSourceNSView) {
        entries.removeAll { $0.view == nil || $0.view === view }
    }

    // The drag view covers the label only. Use its live position and the
    // measured width of the whole chip, including the separate close button.
    func closeTarget(at point: NSPoint, in scroll: NSScrollView) -> TabDragSourceNSView? {
        let local = scroll.convert(point, from: nil)
        guard scroll.visibleRect.contains(local), Capsule().path(in: scroll.bounds).contains(local) else { return nil }
        for box in entries {
            guard let view = box.view, view.window === scroll.window,
                  view.enclosingScrollView === scroll, !view.isHiddenOrHasHiddenAncestor,
                  let width = view.chipWidth, view.onMiddleClose != nil,
                  view.store?.activeTabDrag == nil else { continue }
            var rect = view.convert(view.bounds, to: nil)
            rect.size.width = width
            if rect.contains(point) { return view }
        }
        return nil
    }

    func setBarHovered(_ hovered: Bool, view: NSView, in window: NSWindow) {
        let winId = ObjectIdentifier(window)
        let viewId = ObjectIdentifier(view)
        if hovered {
            hoveredBarsByWindow[winId, default: []].insert(viewId)
        } else {
            hoveredBarsByWindow[winId]?.remove(viewId)
            if hoveredBarsByWindow[winId]?.isEmpty == true {
                hoveredBarsByWindow.removeValue(forKey: winId)
            }
        }
        syncMovable(for: window)
    }

    func cleanupBar(view: NSView, in window: NSWindow?) {
        guard let window else { return }
        let winId = ObjectIdentifier(window)
        let viewId = ObjectIdentifier(view)
        hoveredBarsByWindow[winId]?.remove(viewId)
        if hoveredBarsByWindow[winId]?.isEmpty == true {
            hoveredBarsByWindow.removeValue(forKey: winId)
        }
        syncMovable(for: window)
    }

    func setDragging(_ dragging: Bool, in window: NSWindow) {
        let winId = ObjectIdentifier(window)
        if dragging {
            activeDragWindows.insert(winId)
        } else {
            activeDragWindows.remove(winId)
        }
        syncMovable(for: window)
    }

    private func syncMovable(for window: NSWindow) {
        let winId = ObjectIdentifier(window)
        let isHoveringBar = !(hoveredBarsByWindow[winId]?.isEmpty ?? true)
        let isDraggingTab = activeDragWindows.contains(winId)
        let shouldBeMovable = !isHoveringBar && !isDraggingTab
        if window.isMovable != shouldBeMovable {
            window.isMovable = shouldBeMovable
        }
    }

    func insertBeforeRepoId(in sessionId: UUID, at screenPoint: NSPoint, excluding draggedRepoId: UUID?) -> UUID? {
        entries.removeAll { $0.view == nil }

        let frames: [(repoId: UUID, frame: NSRect)] = entries.compactMap { box in
            guard let view = box.view,
                  view.sessionId == sessionId,
                  let window = view.window else {
                return nil
            }
            let rectInWindow = view.convert(view.bounds, to: nil)
            let screenRect = window.convertToScreen(rectInWindow)
            return (view.repoId, screenRect)
        }
        .sorted { $0.frame.minX < $1.frame.minX }

        for item in frames {
            if item.repoId == draggedRepoId { continue }
            if screenPoint.x < item.frame.midX {
                return item.repoId
            }
        }
        return nil
    }
}

// MARK: - Floating Ghost Preview Panel

@Observable
@MainActor
private final class TabDragGhostModel {
    var title: String = ""
    var accentColor: Color = Color(hex: 0x3B82F6)
    var badgeText: String? = nil
    var badgeColor: Color = Color(hex: 0x3B82F6)
}

private struct TabDragGhostView: View {
    let model: TabDragGhostModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(model.accentColor)
                .frame(width: 14, height: 14)

            Text(model.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let badge = model.badgeText {
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(model.badgeColor, in: Capsule(style: .continuous))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            Capsule(style: .continuous)
                .fill(GitXTheme.cardSurface(scheme: scheme).opacity(0.96))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(model.accentColor.opacity(0.55), lineWidth: 1.2)
                }
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.42 : 0.18), radius: 14, x: 0, y: 6)
        }
        .padding(16)
        .fixedSize()
    }
}

@MainActor
private final class TabDragGhostPanel: NSPanel {
    private let model = TabDragGhostModel()
    private let hostingView: NSHostingView<TabDragGhostView>
    private var lastBadgeText: String?

    init() {
        self.hostingView = NSHostingView(rootView: TabDragGhostView(model: model))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 160, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentView = hostingView
    }

    func show(title: String, accentColor: Color, badgeText: String?, badgeColor: Color, at screenPoint: NSPoint) {
        model.title = title
        model.accentColor = accentColor
        model.badgeText = badgeText
        model.badgeColor = badgeColor
        lastBadgeText = badgeText
        hostingView.layoutSubtreeIfNeeded()
        setContentSize(hostingView.fittingSize)
        move(to: screenPoint)
        orderFrontRegardless()
    }

    func update(badgeText: String?, badgeColor: Color, at screenPoint: NSPoint) {
        model.badgeColor = badgeColor
        if lastBadgeText != badgeText {
            model.badgeText = badgeText
            lastBadgeText = badgeText
            hostingView.layoutSubtreeIfNeeded()
            setContentSize(hostingView.fittingSize)
        }
        move(to: screenPoint)
    }

    private func move(to screenPoint: NSPoint) {
        let size = frame.size
        setFrameOrigin(NSPoint(x: screenPoint.x - size.width / 2, y: screenPoint.y - size.height / 2))
    }

    func dismiss() {
        orderOut(nil)
    }
}

// MARK: - Single Container Hover Lock (Prevents per-chip NSTrackingArea IPC spam while scrolling)

private struct TabBarHoverLockOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> TabBarHoverLockNSView {
        TabBarHoverLockNSView()
    }

    func updateNSView(_ nsView: TabBarHoverLockNSView, context: Context) {}
}

@MainActor
private final class TabBarHoverLockNSView: NSView {
    private struct MiddlePress {
        weak var source: TabDragSourceNSView?
        let repoId: UUID
        let point: NSPoint
        let scrollOrigin: NSPoint
    }

    private weak var trackedWindow: NSWindow?
    private var trackingArea: NSTrackingArea?
    private var eventMonitor: Any?
    private var middlePress: MiddlePress?

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if let window {
            TabDragCoordinator.shared.setBarHovered(true, view: self, in: window)
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        middlePress = nil
        if let window {
            TabDragCoordinator.shared.setBarHovered(false, view: self, in: window)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if trackedWindow !== window {
            middlePress = nil
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: trackedWindow)
            center.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
            TabDragCoordinator.shared.cleanupBar(view: self, in: trackedWindow)
            trackedWindow = window
            if let window {
                center.addObserver(self, selector: #selector(cancelMiddlePress(_:)),
                                   name: NSWindow.didResignKeyNotification, object: window)
                center.addObserver(self, selector: #selector(cancelMiddlePress(_:)),
                                   name: NSApplication.didResignActiveNotification, object: nil)
            }
        }

        // One local monitor for this strip. Its view never wins hit testing.
        if window != nil, eventMonitor == nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.scrollWheel, .otherMouseDown, .otherMouseDragged, .otherMouseUp,
                           .leftMouseDown, .rightMouseDown, .keyDown]
            ) { [weak self] event in
                self?.handle(event) == true ? nil : event
            }
        } else if window == nil, let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    @objc private func cancelMiddlePress(_ notification: Notification) {
        middlePress = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        let press = middlePress
        middlePress = nil
        switch event.type {
        case .scrollWheel: return scrollTabs(with: event)
        case .otherMouseDown: break
        case .otherMouseDragged, .otherMouseUp: guard press != nil else { return false }
        default: return false
        }
        guard event.buttonNumber == 2, let window, event.window === window,
              window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor,
              let scroll = enclosingScrollView,
              let target = TabDragCoordinator.shared.closeTarget(at: event.locationInWindow, in: scroll)
        else { return false }

        let point = event.locationInWindow
        let origin = scroll.contentView.bounds.origin
        if event.type == .otherMouseDown {
            middlePress = MiddlePress(source: target, repoId: target.repoId, point: point, scrollOrigin: origin)
        } else if let press, press.source === target, press.repoId == target.repoId, press.scrollOrigin == origin,
                  hypot(point.x - press.point.x, point.y - press.point.y) <= 5 {
            // Keep the original down point through jitter. Once invalidated,
            // a drag back onto this chip cannot re-arm a cancelled click.
            if event.type == .otherMouseDragged {
                middlePress = press
            } else {
                target.onMiddleClose?()
            }
        }
        return true
    }

    private func scrollTabs(with event: NSEvent) -> Bool {
        // Leave horizontal input, trackpad gestures and their momentum to the native scroll view.
        guard let window, event.window === window,
              event.scrollingDeltaX == 0, event.scrollingDeltaY != 0,
              event.phase.isEmpty, event.momentumPhase.isEmpty,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
              let scroll = enclosingScrollView, !scroll.isHiddenOrHasHiddenAncestor,
              scroll.visibleRect.contains(scroll.convert(event.locationInWindow, from: nil)) else { return false }

        let clip = scroll.contentView
        guard clip.documentRect.width > clip.bounds.width else { return false }
        // Discrete wheels report lines. Precise wheels already report points in the user's scroll direction.
        let distance = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : wheelStep)
        let target = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: -distance, dy: 0))
        guard target.minX != clip.bounds.minX else { return false }
        clip.scroll(to: target.origin)
        scroll.reflectScrolledClipView(clip)
        return true
    }
}

// MARK: - AppKit Drag Source View (Uses window.trackEvents, no system NSDraggingSession)

private struct TabDragSourceOverlay: NSViewRepresentable {
    let sessionId: UUID
    let repoId: UUID
    let previewTitle: String
    let accentColor: Color
    let store: AppStore
    let chipWidth: CGFloat?
    let onMiddleClose: (() -> Void)?
    let onPress: (Bool) -> Void
    let onTap: () -> Void
    let onTearOff: (UUID, NSPoint) -> Void

    func makeNSView(context: Context) -> TabDragSourceNSView {
        let view = TabDragSourceNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: TabDragSourceNSView, context: Context) {
        nsView.identifier = NSUserInterfaceItemIdentifier("repository-tab-\(repoId)")
        nsView.sessionId = sessionId
        nsView.repoId = repoId
        nsView.previewTitle = previewTitle
        nsView.accentColor = accentColor
        nsView.store = store
        nsView.chipWidth = chipWidth
        nsView.onMiddleClose = context.environment.isEnabled ? onMiddleClose : nil
        nsView.onPress = onPress
        nsView.onTap = onTap
        nsView.onTearOff = onTearOff
    }
}

@MainActor
private final class TabDragSourceNSView: NSView {
    var sessionId: UUID = UUID()
    var repoId: UUID = UUID()
    var previewTitle: String = ""
    var accentColor: Color = Color(hex: 0x3B82F6)
    weak var store: AppStore?
    var chipWidth: CGFloat?
    var onMiddleClose: (() -> Void)?
    var onPress: ((Bool) -> Void)?
    var onTap: (() -> Void)?
    var onTearOff: ((UUID, NSPoint) -> Void)?

    private enum DragResolution {
        case none
        case reorderInPlace(before: UUID?)
        case transferToWindow(targetSessionId: UUID, before: UUID?)
        case tearOff
        case moveSoleWindow
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            TabDragCoordinator.shared.register(self)
        } else {
            TabDragCoordinator.shared.unregister(self)
        }
    }

    override func mouseDown(with downEvent: NSEvent) {
        guard let window else { return }

        TabDragCoordinator.shared.setDragging(true, in: window)

        let startInWindow = convert(downEvent.locationInWindow, from: nil)
        var didBeginDrag = false
        var releasedInside = false
        var cancelled = false
        var lastResolution: DragResolution = .none
        var lastScreenPoint = NSPoint.zero
        var activeGhostPanel: TabDragGhostPanel?

        // Preview on mouse-down. Only a release inside the same tab commits
        // the switch, so dragging an inactive tab never opens its workspace.
        onPress?(true)
        defer { TabDragCoordinator.shared.setDragging(false, in: window) }

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { [weak self] event, stop in
            guard let self, let event else {
                stop.pointee = true
                return
            }

            switch event.type {
            case .keyDown:
                if event.keyCode == 53 { // Escape cancels drag
                    cancelled = true
                    stop.pointee = true
                }

            case .leftMouseDragged:
                let currentLocal = self.convert(event.locationInWindow, from: nil)
                guard didBeginDrag || hypot(currentLocal.x - startInWindow.x, currentLocal.y - startInWindow.y) > 5 else { return }
                let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
                lastScreenPoint = screenPoint

                if !didBeginDrag {
                    didBeginDrag = true
                    self.onPress?(false)
                    let (resolution, state, badgeText, badgeColor) = self.evaluateTarget(at: screenPoint)
                    lastResolution = resolution
                    self.store?.activeTabDrag = state
                    let panel = activeGhostPanel ?? TabDragGhostPanel()
                    activeGhostPanel = panel
                    panel.show(
                        title: self.previewTitle,
                        accentColor: self.accentColor,
                        badgeText: badgeText,
                        badgeColor: badgeColor,
                        at: screenPoint
                    )
                } else {
                    let (resolution, state, badgeText, badgeColor) = self.evaluateTarget(at: screenPoint)
                    lastResolution = resolution
                    if self.store?.activeTabDrag != state {
                        self.store?.activeTabDrag = state
                    }
                    activeGhostPanel?.update(badgeText: badgeText, badgeColor: badgeColor, at: screenPoint)
                }

            case .leftMouseUp:
                releasedInside = self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                if didBeginDrag { lastScreenPoint = window.convertPoint(toScreen: event.locationInWindow) }
                stop.pointee = true

            default:
                break
            }
        }

        if !didBeginDrag {
            if !cancelled && releasedInside { onTap?() }
            onPress?(false)
            return
        }

        activeGhostPanel?.dismiss()
        store?.activeTabDrag = nil
        guard !cancelled else { return }

        let capturedResolution = lastResolution
        let capturedPoint = lastScreenPoint
        let capturedRepoId = repoId
        let capturedSessionId = sessionId
        let capturedStore = store
        let capturedOnTearOff = onTearOff

        DispatchQueue.main.async {
            switch capturedResolution {
            case .none:
                break
            case let .reorderInPlace(beforeId):
                guard let store = capturedStore,
                      let sourceSession = store.session(for: capturedSessionId) else { return }
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                    store.reorderTab(capturedRepoId, before: beforeId, in: sourceSession)
                }
            case let .transferToWindow(targetId, beforeId):
                guard let store = capturedStore else { return }
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    store.transferTab(capturedRepoId, from: capturedSessionId, to: targetId, before: beforeId)
                }
            case .tearOff:
                capturedOnTearOff?(capturedRepoId, capturedPoint)
            case .moveSoleWindow:
                capturedStore?.moveWindow(for: capturedSessionId, toDropPoint: capturedPoint)
            }
        }
    }

    private func evaluateTarget(at screenPoint: NSPoint) -> (
        resolution: DragResolution,
        state: ActiveTabDragState,
        badgeText: String?,
        badgeColor: Color
    ) {
        guard let store, let sourceSession = store.session(for: sessionId) else {
            return (.none, ActiveTabDragState(repoId: repoId, sourceSessionId: sessionId), nil, Color(hex: 0x3B82F6))
        }

        let canTearOff = sourceSession.isPrimary || sourceSession.openTabRepoIds.count > 1
        let hitSessionId = store.frontmostWindowSessionId(atScreenPoint: screenPoint)

        if let hitSessionId, hitSessionId != sessionId {
            // Hovering over another GitX window
            let targetFrame = store.windowFrame(for: hitSessionId)
            let isInTabBarZone = targetFrame.map { screenPoint.y >= $0.maxY - 64 } ?? false
            let insertBefore = isInTabBarZone
                ? TabDragCoordinator.shared.insertBeforeRepoId(in: hitSessionId, at: screenPoint, excluding: repoId)
                : nil
            let state = ActiveTabDragState(
                repoId: repoId,
                sourceSessionId: sessionId,
                hoveredTargetSessionId: hitSessionId,
                hoveredInsertBeforeRepoId: insertBefore,
                willTearOffToNewWindow: false
            )
            return (.transferToWindow(targetSessionId: hitSessionId, before: insertBefore), state, L10n.t("松手移入窗口", "Drop to move"), Color(hex: 0x3B82F6))
        }

        if hitSessionId == sessionId, let sourceFrame = store.windowFrame(for: sessionId) {
            if screenPoint.y >= sourceFrame.maxY - 56 {
                // Reordering inside the source tab bar
                let insertBefore = TabDragCoordinator.shared.insertBeforeRepoId(in: sessionId, at: screenPoint, excluding: repoId)
                let state = ActiveTabDragState(
                    repoId: repoId,
                    sourceSessionId: sessionId,
                    hoveredTargetSessionId: sessionId,
                    hoveredInsertBeforeRepoId: insertBefore,
                    willTearOffToNewWindow: false
                )
                return (.reorderInPlace(before: insertBefore), state, nil, Color(hex: 0x3B82F6))
            }

            // Pulled downward away from the tab bar inside the same window
            if canTearOff {
                let state = ActiveTabDragState(
                    repoId: repoId,
                    sourceSessionId: sessionId,
                    hoveredTargetSessionId: nil,
                    hoveredInsertBeforeRepoId: nil,
                    willTearOffToNewWindow: true
                )
                return (.tearOff, state, L10n.t("松手新建窗口", "Drop for new window"), Color(hex: 0xF06A4E))
            } else {
                let state = ActiveTabDragState(
                    repoId: repoId,
                    sourceSessionId: sessionId,
                    hoveredTargetSessionId: nil,
                    hoveredInsertBeforeRepoId: nil,
                    willTearOffToNewWindow: false
                )
                return (.none, state, nil, Color(hex: 0x3B82F6))
            }
        }

        // Outside every GitX window
        if canTearOff {
            let state = ActiveTabDragState(
                repoId: repoId,
                sourceSessionId: sessionId,
                hoveredTargetSessionId: nil,
                hoveredInsertBeforeRepoId: nil,
                willTearOffToNewWindow: true
            )
            return (.tearOff, state, L10n.t("松手新建窗口", "Drop for new window"), Color(hex: 0xF06A4E))
        } else {
            let state = ActiveTabDragState(
                repoId: repoId,
                sourceSessionId: sessionId,
                hoveredTargetSessionId: nil,
                hoveredInsertBeforeRepoId: nil,
                willTearOffToNewWindow: false
            )
            return (.moveSoleWindow, state, L10n.t("松手移动窗口", "Drop to move window"), Color(hex: 0x3B82F6))
        }
    }
}

// MARK: - SwiftUI Drop Delegate (Preserved for Sidebar -> TabBar Dragging)

private struct TabBarDropDelegate: DropDelegate {
    let onTargetChange: (Bool) -> Void
    let onUpdate: () -> Void
    let onPerformTransfer: (UUID?, UUID) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        onTargetChange(true)
    }

    func dropExited(info: DropInfo) {
        onTargetChange(false)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        onUpdate()
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        onTargetChange(false)
        guard let provider = info.itemProviders(for: [.plainText]).first else {
            return false
        }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let string = object as? String,
                  let decoded = TabDragPayload.decode(string) else {
                return
            }
            DispatchQueue.main.async {
                onPerformTransfer(decoded.sourceSessionId, decoded.repoId)
            }
        }
        return true
    }
}
