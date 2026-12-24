import AppKit
import Foundation
import Testing
@testable import GitX

@MainActor
struct InterfaceStyleTests {
    @Test func freshInstallUsesGlassAndRestoresEitherChoice() async throws {
        try await withDemo { persistence, repo, _ in
            #expect(AppSettings().interfaceStyle == .glass)
            let store = AppStore(persistence: persistence)
            #expect(store.settings.interfaceStyle == .glass)
            store.settings.autoCheckUpdates = false
            store.settings.autoRefreshEnabled = false
            await store.bootstrap()
            store.repositories = [repo]
            store.openRepository(repo.id)
            store.togglePinTab(repo.id)
            // A new user who never opened Settings must not look like a catalog-only upgrade.
            let firstRestart = AppStore(persistence: persistence)
            #expect(firstRestart.openTabRepoIds == [repo.id])
            #expect(firstRestart.settings.interfaceStyle == .glass)

            for style in [InterfaceStyle.classic, .glass] {
                firstRestart.setInterfaceStyle(style)
                #expect(firstRestart.settings.interfaceStyle == style)
                let restored = AppStore(persistence: persistence)
                #expect(restored.settings.interfaceStyle == style)
                #expect(restored.openTabRepoIds == [repo.id])
                #expect(restored.pinnedTabRepoIds == [repo.id])
            }
        }
    }

    @Test func legacySettingsKeepClassicAndPreserveOtherPreferences() async throws {
        try await withDemo { persistence, _, _ in
            let legacyJSON = """
            {
                "themeMode": "dark", "language": "en", "changesViewMode": "staging",
                "autoCheckUpdates": false, "autoRefreshEnabled": false, "useChangesTreeView": true
            }
            """
            try Data(legacyJSON.utf8).write(to: persistence.baseDirectory.appendingPathComponent("settings.json"))
            let store = AppStore(persistence: persistence)
            var expected = AppSettings(
                interfaceStyle: .classic, themeMode: .dark, autoRefreshEnabled: false, autoCheckUpdates: false,
                language: .en, changesViewMode: .staging, useChangesTreeView: true
            )
            #expect(store.settings == expected)

            store.setInterfaceStyle(.glass)
            expected.interfaceStyle = .glass
            #expect(store.settings == expected)
            #expect(persistence.loadSettings() == expected)
        }
    }

    @Test func existingCatalogWithoutSettingsStartsClassicUntilUserOptsIn() async throws {
        try await withDemo { persistence, repo, _ in
            persistence.saveCatalog(PersistedRepoCatalog(groups: [], repositories: [repo]))
            let store = AppStore(persistence: persistence)
            #expect(store.settings.interfaceStyle == .classic)
            store.setInterfaceStyle(.glass)
            #expect(AppStore(persistence: persistence).settings.interfaceStyle == .glass)
        }
    }

    @Test(arguments: AppThemeMode.allCases)
    func styleAndThemePersistIndependently(theme: AppThemeMode) async throws {
        try await withDemo { persistence, _, _ in
            let store = AppStore(persistence: persistence)
            for style in [InterfaceStyle.classic, .glass] {
                store.setThemeMode(theme)
                store.setInterfaceStyle(style)
                var expected = AppSettings(interfaceStyle: style, themeMode: theme)
                #expect(store.settings == expected)
                #expect(persistence.loadSettings() == expected)

                expected.themeMode = theme == .dark ? .light : .dark
                store.setThemeMode(expected.themeMode)
                #expect(store.settings == expected)
                #expect(persistence.loadSettings() == expected)
            }
        }
    }

    @Test func windowsShareStyleWithoutLosingSessionOrWorkspaceState() async throws {
        try await withDemo { persistence, alpha, beta in
            let store = AppStore(persistence: persistence)
            store.settings.autoRefreshEnabled = false
            store.settings.autoCheckUpdates = false
            store.repositories = [alpha, beta]
            let primary = store.primarySession
            store.openRepository(alpha.id, in: primary)
            store.openRepository(beta.id, in: primary)
            store.togglePinTab(alpha.id, in: primary)
            let secondaryID = store.openNewWindow(with: alpha.id)
            let secondary = try #require(store.session(for: secondaryID))
            primary.isSidebarVisible = true
            secondary.isSidebarVisible = false
            store.searchText = "Demo"
            let workspace = store.workspaceModel(for: beta)
            workspace.selectedTab = .changes
            workspace.commitSummary = "Demo draft"
            workspace.fileFilterText = "sample.swift"

            let switches = [(secondary, primary, InterfaceStyle.classic), (primary, secondary, InterfaceStyle.glass)]
            for (source, other, style) in switches {
                store.activeWindowId = source.id
                store.showRepoRefDrawer = !source.isSidebarVisible
                let drawerVisible = store.showRepoRefDrawer
                store.setInterfaceStyle(style)
                #expect(store.windowSessions.count == 2)
                #expect(store.activeWindowId == source.id)
                #expect(store.activeSession === source)
                #expect(store.settings.interfaceStyle == style)
                store.activeWindowId = other.id
                #expect(store.activeSession === other)
                #expect(store.settings.interfaceStyle == style)

                #expect(primary.selectedDestination == .repository(beta.id))
                #expect(primary.openTabRepoIds == [alpha.id, beta.id])
                #expect(primary.pinnedTabRepoIds == [alpha.id])
                #expect(primary.recentRepoIds == [beta.id, alpha.id])
                #expect(secondary.selectedDestination == .repository(alpha.id))
                #expect(secondary.openTabRepoIds == [alpha.id])
                #expect(secondary.pinnedTabRepoIds.isEmpty)
                #expect(primary.isSidebarVisible)
                #expect(!secondary.isSidebarVisible)
                #expect(store.showRepoRefDrawer == drawerVisible)
                #expect(store.searchText == "Demo")
                #expect(store.workspaceModel(for: beta) === workspace)
                #expect(workspace.selectedTab == .changes)
                #expect(workspace.commitSummary == "Demo draft")
                #expect(workspace.fileFilterText == "sample.swift")
            }
        }
    }

    private func withDemo(
        _ test: @MainActor (RepoStorePersistence, SavedRepository, SavedRepository) async throws -> Void
    ) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("GitX-Style-Demo-\(UUID())", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let appearance = NSApp?.appearance
        let language = L10n.current
        defer {
            NSApp?.appearance = appearance
            L10n.current = language
            try? files.removeItem(at: root)
        }

        // Empty repositories with unborn branches. No Git process, templates, remotes or inherited config.
        func repository(_ name: String) throws -> SavedRepository {
            let directory = root.appendingPathComponent(name, isDirectory: true)
            let git = directory.appendingPathComponent(".git", isDirectory: true)
            try files.createDirectory(at: git.appendingPathComponent("objects"), withIntermediateDirectories: true)
            try files.createDirectory(at: git.appendingPathComponent("refs/heads"), withIntermediateDirectories: true)
            try Data("ref: refs/heads/main\n".utf8).write(to: git.appendingPathComponent("HEAD"))
            return SavedRepository(name: name, path: directory.path)
        }

        let settings = root.appendingPathComponent("AppSupport", isDirectory: true)
        try files.createDirectory(at: settings, withIntermediateDirectories: false)
        try await test(RepoStorePersistence(baseDirectory: settings), repository("Demo Alpha"), repository("Demo Beta"))
    }
}
