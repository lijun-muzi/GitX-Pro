import SwiftUI

@main
struct GitXApp: App {
    @State private var store: AppStore?
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let lang = store?.settings.language ?? L10n.current

        WindowGroup {
            Group {
                if let store {
                    MainView(session: store.primarySession)
                        .environment(store)
                        .environment(store.primarySession)
                        .environment(\.appLanguage, store.settings.language)
                        .environment(\.locale, store.settings.language.locale)
                        .interfaceStyle(store.settings.interfaceStyle, transparency: store.glassTransparency)
                        .preferredColorScheme(store.settings.themeMode.colorScheme)
                } else {
                    UpgradeStartupView {
                        if store == nil { store = AppStore() }
                    }
                }
            }
            .frame(minWidth: 1020, minHeight: 680)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1320, height: 840)
        .commands {
            if let store { workspaceCommands(store, lang: lang) }
        }

        WindowGroup(id: "workspace-window", for: UUID.self) { $sessionId in
            if let store {
                SecondaryWindowRoot(sessionId: sessionId)
                    .environment(store)
                    .environment(\.appLanguage, store.settings.language)
                    .environment(\.locale, store.settings.language.locale)
                    .interfaceStyle(store.settings.interfaceStyle, transparency: store.glassTransparency)
                    .preferredColorScheme(store.settings.themeMode.colorScheme)
                    .frame(minWidth: 900, minHeight: 620)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1180, height: 780)

        Window(lang.t("设置", "Settings"), id: "settings-window") {
            if let store {
                SettingsView()
                    .environment(store)
                    .environment(\.appLanguage, store.settings.language)
                    .environment(\.locale, store.settings.language.locale)
                    .interfaceStyle(store.settings.interfaceStyle, transparency: store.glassTransparency)
                    .preferredColorScheme(store.settings.themeMode.colorScheme)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }

    @CommandsBuilder
    private func workspaceCommands(_ store: AppStore, lang: AppLanguage) -> some Commands {
        CommandGroup(after: .appInfo) {
            Button(lang.t("检查更新...", "Check for Updates...")) {
                store.bringPrimaryWindowToFront()
                Task {
                    await store.checkForUpdates(manual: true, openSheet: true)
                }
            }
        }

        CommandGroup(replacing: .appSettings) {
            Button(lang.t("设置...", "Settings...")) {
                openWindow(id: "settings-window")
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button(lang.t("新建窗口", "New Window")) {
                let newId = store.openNewWindow(with: nil)
                openWindow(id: "workspace-window", value: newId)
            }
            .keyboardShortcut("n", modifiers: .command)

            Divider()

            Button(lang.t("添加本地仓库...", "Add Local Repository...")) {
                store.addLocalRepositoryPanel()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])

            Button(lang.t("从 URL 克隆...", "Clone from URL...")) {
                store.showCloneSheet = true
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button(lang.t("扫描文件夹...", "Scan Folder...")) {
                store.showScanSheet = true
            }
        }

        CommandMenu(lang.t("导航", "Navigate")) {
            Button(lang.t("快速切换仓库...", "Quick Switch Repository...")) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    store.activeSession.showQuickSwitcher.toggle()
                }
            }
            .keyboardShortcut("k", modifiers: .command)

            Button(lang.t("全局总览", "Overview")) {
                store.activeSession.selectedDestination = .dashboard
            }
            .keyboardShortcut("1", modifiers: .command)

            Button(lang.t("数据统计", "Statistics")) {
                store.activeSession.selectedDestination = .globalStats
            }
            .keyboardShortcut("2", modifiers: .command)

            Divider()

            Menu(lang.t("界面样式", "Interface Style")) {
                Picker(lang.t("界面样式", "Interface Style"), selection: Binding(
                    get: { store.settings.interfaceStyle },
                    set: { store.setInterfaceStyle($0) }
                )) {
                    Text(lang.t("经典版", "Classic")).tag(InterfaceStyle.classic)
                    Text(lang.t("Liquid Glass 新版", "Liquid Glass")).tag(InterfaceStyle.glass)
                }
                .pickerStyle(.inline)
            }

            Button(lang.t("切换侧边栏", "Toggle Sidebar")) {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    store.activeSession.isSidebarVisible.toggle()
                }
            }
            .keyboardShortcut("\\", modifiers: .command)

            Button(lang.t("切换深色 / 浅色模式", "Toggle Dark / Light Mode")) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.toggleDarkMode()
                }
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            Button(lang.t("显示/隐藏分支栏", "Show/Hide Branch Drawer")) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
                    store.showRepoRefDrawer.toggle()
                }
            }
            .keyboardShortcut("b", modifiers: [.command, .option])

            Divider()

            Button(lang.t("切换上一个仓库", "Switch to Previous Repository")) {
                store.switchToPreviousRepository()
            }
            .keyboardShortcut(.tab, modifiers: .control)

            Button(lang.t("上一个活跃标签", "Previous Open Tab")) {
                store.selectAdjacentOpenTab(delta: -1)
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])

            Button(lang.t("下一个活跃标签", "Next Open Tab")) {
                store.selectAdjacentOpenTab(delta: 1)
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])

            Button(lang.t("关闭当前仓库标签", "Close Current Repository Tab")) {
                if case let .repository(id) = store.activeSession.selectedDestination {
                    store.closeTab(id, in: store.activeSession)
                }
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])

            Divider()

            Button(lang.t("文件状态", "Changes")) { store.selectActiveWorkspaceTab(.changes) }
                .keyboardShortcut("1", modifiers: .option)
            Button(lang.t("提交历史", "History")) { store.selectActiveWorkspaceTab(.history) }
                .keyboardShortcut("2", modifiers: .option)
            Button(lang.t("分支贮藏", "Branches & Stashes")) { store.selectActiveWorkspaceTab(.branches) }
                .keyboardShortcut("3", modifiers: .option)
            Button(lang.t("仓库统计", "Repository Stats")) { store.selectActiveWorkspaceTab(.stats) }
                .keyboardShortcut("4", modifiers: .option)

            Divider()

            Button(lang.t("刷新所有仓库状态", "Refresh All Repositories")) {
                Task { await store.refreshAllStatuses() }
            }
            .keyboardShortcut("r", modifiers: .command)

            Button(lang.t("一键全部 Fetch", "Fetch All Repositories")) {
                Task { await store.fetchAllRepositories() }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        }
    }
}

private struct SecondaryWindowRoot: View {
    let sessionId: UUID?
    @Environment(AppStore.self) private var store

    var body: some View {
        let resolvedSession = sessionId.flatMap { store.session(for: $0) } ?? store.primarySession
        MainView(session: resolvedSession)
            .environment(resolvedSession)
    }
}
