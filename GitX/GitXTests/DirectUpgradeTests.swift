import Foundation
import Testing
@testable import GitX

struct DirectUpgradeTests {
    @Test func onlyEarlierCopiesFromTheSameInstallationBlockStartup() {
        let current = URL(fileURLWithPath: "/Applications/GitX-Pro.app")
        let backup = current.deletingLastPathComponent()
            .appendingPathComponent(".GitX-Pro-update-backup-\(UUID().uuidString).app")
        #expect(UpgradePredecessor.matches(current: current, candidate: current, launchedEarlier: true))
        #expect(UpgradePredecessor.matches(current: current, candidate: backup, launchedEarlier: true))
        #expect(!UpgradePredecessor.matches(current: current, candidate: current, launchedEarlier: false))
        for path in ["/tmp/GitX-Pro.app", "/Applications/.GitX-Pro-update-backup-invalid.app",
                     "/tmp/\(backup.lastPathComponent)", "/tmp/DerivedData/Debug/GitX-Pro.app"] {
            #expect(!UpgradePredecessor.matches(current: current, candidate: URL(fileURLWithPath: path), launchedEarlier: true))
        }
    }

    @Test func matchesLegacyReadOnlyInstallRedirects() {
        for path in ["/Volumes/GitX/GitX-Pro.app", "/private/tmp/AppTranslocation/UUID/d/GitX-Pro.app"] {
            let source = URL(fileURLWithPath: path)
            #expect(UpgradePredecessor.matches(current: URL(fileURLWithPath: "/Applications/GitX-Pro.app"),
                                               candidate: source, launchedEarlier: true))
            #expect(!UpgradePredecessor.matches(current: URL(fileURLWithPath: "/tmp/GitX-Pro.app"),
                                                candidate: source, launchedEarlier: true))
        }
    }

    @Test func processStartTimeIsAvailableWithoutLaunchServices() throws {
        let start = try #require(UpgradePredecessor.startTime(pid: ProcessInfo.processInfo.processIdentifier))
        #expect(start <= Date())
        #expect(UpgradePredecessor.startTime(pid: -1) == nil)
    }

    @MainActor
    @Test func restoresV012CatalogSettingsAndProtectedFilesWithoutIntermediateLaunch() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lists = root.appendingPathComponent("changelists")
        try fm.createDirectory(at: lists, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let repo = UUID(), group = UUID(), list = UUID()
        // Use the v0.1.2 wire format, deliberately omitting parentRepositoryId.
        let catalog = """
        {
          "groups":[{"name":"Projects","id":"\(group)","isExpanded":true,"sortOrder":0}],
          "repositories":[{"name":"Demo","id":"\(repo)","path":"/tmp/Demo","groupId":"\(group)",
            "accentIndex":2,"addedAt":"2026-12-22T10:00:00Z","isPinned":true,"iconFileName":"demo.png"}],
          "openTabRepoIds":["\(repo)"],"pinnedTabRepoIds":["\(repo)"]
        }
        """
        let settings = """
        {"themeMode":"dark","language":"en","skippedUpdateVersion":"0.1.3","changesViewMode":"staging",
         "autoRefreshEnabled":false,"useChangesTreeView":true,"autoCheckUpdates":true}
        """
        let changes = """
        {"lists":[
        {"id":"\(UUID())","name":"Changes","comment":"","accentIndex":1,"isActive":true,
        "isDefault":true,"isExcludedFromCommit":false,"filePaths":["README.md"],"isCollapsed":false},
        {"id":"\(list)","name":"Local","comment":"Private","accentIndex":1,
        "isActive":false,"isDefault":false,"isExcludedFromCommit":true,
        "filePaths":["local.config"],"isCollapsed":true}]}
        """
        try Data(catalog.utf8).write(to: root.appendingPathComponent("repositories.json"))
        try Data(settings.utf8).write(to: root.appendingPathComponent("settings.json"))
        try Data(changes.utf8).write(to: lists.appendingPathComponent("\(repo).json"))
        let persistence = RepoStorePersistence(baseDirectory: root)
        let originalLanguage = L10n.current
        defer { L10n.current = originalLanguage }
        let store = AppStore(persistence: persistence)
        let restored = try #require(store.topLevelRepositories.first)
        #expect(restored.id == repo && restored.groupId == group && restored.isPinned)
        #expect(restored.iconFileName == "demo.png")
        #expect(store.groups.first?.id == group)
        #expect(store.openTabRepoIds == [repo])
        #expect(store.pinnedTabRepoIds == [repo])
        #expect(store.settings.themeMode == .dark && store.settings.language == .en)
        #expect(store.settings.changesViewMode == .staging && store.settings.useChangesTreeView)
        #expect(store.settings.skippedUpdateVersion == "0.1.3")
        let state = persistence.loadChangeListState(for: repo)
        #expect(state.lists.first(where: \.isActive)?.filePaths == ["README.md"])
        let protected = try #require(state.lists.first { $0.id == list })
        #expect(protected.isExcludedFromCommit && protected.filePaths == ["local.config"])
        store.saveCatalog()
        persistence.saveChangeListState(state, for: repo)
        persistence.saveSettings(store.settings)
        #expect(persistence.loadCatalog().repositories == [restored])
        #expect(persistence.loadChangeListState(for: repo) == state)
        #expect(persistence.loadSettings() == store.settings)
    }
}
