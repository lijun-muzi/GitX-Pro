import AppKit
import Foundation
import Testing
@testable import GitX

struct DiffParserTests {
    @Test func parsesMultiHunkDiffAndInlineHighlights() {
        let diff = """
        diff --git a/Sources/App.swift b/Sources/App.swift
        index 1111111..2222222 100644
        --- a/Sources/App.swift
        +++ b/Sources/App.swift
        @@ -1,3 +1,3 @@
         import Foundation
        -let greeting = "Hello World"
        +let greeting = "Hello GitX"
         print(greeting)
        @@ -10,2 +10,3 @@
         func run() {
        +    print("done")
         }
        """

        let files = DiffParser.parse(diffText: diff)
        #expect(files.count == 1)
        let file = files[0]
        #expect(file.newPath == "Sources/App.swift")
        #expect(file.hunks.count == 2)
        #expect(file.additionsCount == 2)
        #expect(file.deletionsCount == 1)

        let firstHunk = file.hunks[0]
        #expect(firstHunk.lines.count == 4)
        let delLine = firstHunk.lines[1]
        let addLine = firstHunk.lines[2]
        #expect(delLine.kind == .deletion)
        #expect(delLine.oldLineNumber == 2)
        #expect(addLine.kind == .addition)
        #expect(addLine.newLineNumber == 2)
        #expect(!delLine.highlightRanges.isEmpty)
        #expect(!addLine.highlightRanges.isEmpty)

        let patch = DiffParser.buildHunkPatch(filePath: file.newPath, oldPath: file.oldPath, hunk: firstHunk)
        #expect(patch.hasPrefix("diff --git a/Sources/App.swift b/Sources/App.swift\n"))
        #expect(patch.contains("@@ -1,3 +1,3 @@"))
        #expect(patch.hasSuffix("\n"))
    }
}

struct CommitGraphLayoutTests {
    @Test func computesLinearBranchedAndMergedLanes() {
        let now = Date()
        let commits = [
            GitCommit(hash: "m1", shortHash: "m1", parents: ["a2", "b1"], authorName: "Dev", authorEmail: "d@e.com", authorDate: now, subject: "Merge branch", body: "", refs: []),
            GitCommit(hash: "b1", shortHash: "b1", parents: ["a1"], authorName: "Dev", authorEmail: "d@e.com", authorDate: now, subject: "Feature commit", body: "", refs: []),
            GitCommit(hash: "a2", shortHash: "a2", parents: ["a1"], authorName: "Dev", authorEmail: "d@e.com", authorDate: now, subject: "Main commit", body: "", refs: []),
            GitCommit(hash: "a1", shortHash: "a1", parents: [], authorName: "Dev", authorEmail: "d@e.com", authorDate: now, subject: "Initial", body: "", refs: [])
        ]

        let rows = CommitGraphLayout.build(commits: commits)
        #expect(rows.count == 4)
        #expect(rows[0].lane == 0)
        #expect(rows[0].outgoingEdges.count == 2)
        #expect(rows[1].lane == 1)
        #expect(rows[2].lane == 0)
        #expect(rows[2].outgoingEdges.first?.toLane == rows[3].lane)
        #expect(rows[3].incomingEdges.count == 1)
    }
}

struct GitStatusParserTests {
    @Test func parsesPorcelainV2Entries() {
        let raw = [
            "# branch.head main",
            "# branch.upstream origin/main",
            "# branch.ab +3 -1",
            "1 M. N... 100644 100644 100644 abcdef1 abcdef2 staged.swift",
            "1 .M N... 100644 100644 100644 abcdef1 abcdef2 unstaged.swift",
            "1 MM N... 100644 100644 100644 abcdef1 abcdef2 both.swift",
            "2 R. N... 100644 100644 100644 abcdef1 abcdef2 R100 new.swift",
            "old.swift",
            "u UU N... 100644 100644 100644 100644 a b c conflict.swift",
            "? untracked.txt"
        ].joined(separator: "\0") + "\0"

        let parsed = GitService.parsePorcelainV2Status(raw)
        #expect(parsed.branch == "main")
        #expect(parsed.upstream == "origin/main")
        #expect(parsed.ahead == 3)
        #expect(parsed.behind == 1)
        #expect(parsed.changes.count == 6)

        #expect(parsed.changes[0].isStaged && !parsed.changes[0].isUnstaged)
        #expect(!parsed.changes[1].isStaged && parsed.changes[1].isUnstaged)
        #expect(parsed.changes[2].isStaged && parsed.changes[2].isUnstaged)
        #expect(parsed.changes[3].path == "new.swift" && parsed.changes[3].oldPath == "old.swift")
        #expect(parsed.changes[4].isConflicted)
        #expect(parsed.changes[5].isUntracked)
    }

    @Test func convertsRemoteURLsToWebURL() {
        #expect(GitService.convertRemoteToWebURL("git@github.com:zcnovice/GitX.git")?.absoluteString == "https://github.com/zcnovice/GitX")
        #expect(GitService.convertRemoteToWebURL("https://github.com/zcnovice/GitX.git")?.absoluteString == "https://github.com/zcnovice/GitX")
        #expect(GitService.convertRemoteToWebURL("ssh://git@gitee.com/user/repo.git")?.absoluteString == "https://gitee.com/user/repo")
    }
}

struct StatsCalculationTests {
    @Test func computesStreaksAndHeatmapGrid() {
        let cal = Calendar(identifier: .gregorian)
        let fmt = DateFormatter()
        fmt.calendar = cal
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"

        let today = cal.startOfDay(for: Date())
        let dayMinus1 = cal.date(byAdding: .day, value: -1, to: today)!
        let dayMinus2 = cal.date(byAdding: .day, value: -2, to: today)!
        let dayMinus10 = cal.date(byAdding: .day, value: -10, to: today)!
        let dayMinus11 = cal.date(byAdding: .day, value: -11, to: today)!
        let dayMinus12 = cal.date(byAdding: .day, value: -12, to: today)!
        let dayMinus13 = cal.date(byAdding: .day, value: -13, to: today)!

        let first = SavedRepository(name: "GitX", path: "Demo/GitX")
        let second = SavedRepository(name: "Wnova", path: "Demo/Wnova")
        let counts = [
            fmt.string(from: today): [first.id: 2, second.id: 1],
            fmt.string(from: dayMinus1): [first.id: 4],
            fmt.string(from: dayMinus2): [second.id: 1],
            fmt.string(from: dayMinus10): [first.id: 1],
            fmt.string(from: dayMinus11): [first.id: 1],
            fmt.string(from: dayMinus12): [first.id: 1],
            fmt.string(from: dayMinus13): [first.id: 1]
        ]

        let snapshot = StatsService.buildStatsSnapshot(dailyRepoCounts: counts, repositories: [first, second], today: today)
        #expect(snapshot.weeks.count == 53)
        #expect(snapshot.totalCommits == 12)
        #expect(snapshot.todayCommits == 3)
        #expect(snapshot.currentStreak == 3)
        #expect(snapshot.longestStreak == 4)
        #expect(snapshot.activeDays == 7)
        #expect(snapshot.repoActivity.first?.name == "GitX")
        #expect(snapshot.repoActivity.first?.commitCount == 10)
    }
}

struct GitServiceIntegrationTests {
    @Test func endToEndRepoLifecycleAndHunkStaging() async throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let path = tempRoot.path
        try await GitService.initRepository(at: path)
        try await GitService.writeLocalConfig(at: path, key: "user.name", value: "GitX Tester")
        try await GitService.writeLocalConfig(at: path, key: "user.email", value: "tester@example.com")

        // Create initial multi-section file and commit
        let fileURL = tempRoot.appendingPathComponent("demo.txt")
        let initialLines = (1...25).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try initialLines.write(to: fileURL, atomically: true, encoding: .utf8)

        try await GitService.stageAll(at: path)
        try await GitService.commit(at: path, message: "feat: initial demo")

        // Modify two well-separated lines to produce 2 hunks
        var modifiedLines = (1...25).map { "line \($0)" }
        modifiedLines[1] = "line 2 modified"
        modifiedLines[22] = "line 23 modified"
        try (modifiedLines.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)

        let working = try await GitService.workingChanges(at: path)
        #expect(working.changes.count == 1)
        let demoChange = working.changes[0]
        #expect(demoChange.isUnstaged)

        let diffFiles = try await GitService.diff(at: path, file: demoChange, staged: false)
        #expect(diffFiles.count == 1)
        #expect(diffFiles[0].hunks.count == 2)

        // Stage ONLY first hunk
        try await GitService.stageHunk(
            at: path,
            filePath: diffFiles[0].newPath,
            oldPath: diffFiles[0].oldPath,
            hunk: diffFiles[0].hunks[0]
        )

        let afterPartialStage = try await GitService.workingChanges(at: path)
        #expect(afterPartialStage.changes[0].isStaged)
        #expect(afterPartialStage.changes[0].isUnstaged)

        try await GitService.commit(at: path, message: "feat: stage first hunk only")

        // Save and pop stash for remaining second hunk
        try await GitService.saveStash(at: path, message: "temp stash", includeUntracked: false)
        let stashes = try await GitService.stashes(at: path)
        #expect(stashes.count == 1)
        try await GitService.popStash(at: path, ref: stashes[0].ref)

        // Branch creation & commit log
        try await GitService.createBranch(at: path, name: "feat/branch-test", checkout: true)
        let branches = try await GitService.branches(at: path)
        #expect(branches.contains { $0.name == "feat/branch-test" && $0.isCurrent })

        let log = try await GitService.commitLog(at: path)
        #expect(log.count == 2)

        let stats = await StatsService.loadSingleRepoStats(
            for: SavedRepository(name: "TempRepo", path: path)
        )
        #expect(stats.totalCommits == 2)
        #expect(stats.todayCommits == 2)
    }
}

struct SourcetreeImporterTests {
    @Test func parsesSynthesizedKeyedArchiverPlistWithNestedGroups() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>$archiver</key>
            <string>NSKeyedArchiver</string>
            <key>$version</key>
            <integer>100000</integer>
            <key>$top</key>
            <dict>
                <key>root</key>
                <dict><key>CF$UID</key><integer>1</integer></dict>
            </dict>
            <key>$objects</key>
            <array>
                <string>$null</string>
                <dict>
                    <key>NS.objects</key>
                    <array>
                        <dict><key>CF$UID</key><integer>2</integer></dict>
                        <dict><key>CF$UID</key><integer>8</integer></dict>
                    </array>
                </dict>
                <dict>
                    <key>isLeaf</key>
                    <false/>
                    <key>name</key>
                    <dict><key>CF$UID</key><integer>3</integer></dict>
                    <key>children</key>
                    <dict><key>CF$UID</key><integer>4</integer></dict>
                </dict>
                <string>Work</string>
                <dict>
                    <key>NS.objects</key>
                    <array>
                        <dict><key>CF$UID</key><integer>5</integer></dict>
                    </array>
                </dict>
                <dict>
                    <key>isLeaf</key>
                    <true/>
                    <key>name</key>
                    <dict><key>CF$UID</key><integer>6</integer></dict>
                    <key>path</key>
                    <dict><key>CF$UID</key><integer>7</integer></dict>
                </dict>
                <string>DemoRepo</string>
                <string>/tmp/nonexistent/DemoRepo</string>
                <dict>
                    <key>isLeaf</key>
                    <integer>1</integer>
                    <key>name</key>
                    <dict><key>CF$UID</key><integer>9</integer></dict>
                    <key>path</key>
                    <dict><key>CF$UID</key><integer>10</integer></dict>
                </dict>
                <string>RootRepo</string>
                <string>/tmp/nonexistent/RootRepo</string>
            </array>
        </dict>
        </plist>
        """

        let plistObj = try PropertyListSerialization.propertyList(from: Data(xml.utf8), options: [], format: nil)
        let binaryData = try PropertyListSerialization.data(fromPropertyList: plistObj, format: .binary, options: 0)
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("st-browser-\(UUID().uuidString).plist")
        try binaryData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let items = try SourcetreeImporter.loadItems(from: tempURL)
        #expect(items.count == 2)
        #expect(items[0].name == "DemoRepo")
        #expect(items[0].path == "/tmp/nonexistent/DemoRepo")
        #expect(items[0].groupName == "Work")
        #expect(items[1].name == "RootRepo")
        #expect(items[1].path == "/tmp/nonexistent/RootRepo")
        #expect(items[1].groupName == nil)
    }

    @Test func parsesRealSourcetreePlistWhenPresent() throws {
        guard SourcetreeImporter.canImport() else { return }
        let items = try SourcetreeImporter.loadItems()
        #expect(!items.isEmpty)
    }
}

@MainActor
struct AppStoreGroupingTests {
    @Test func movesAndReordersRepositoriesAcrossGroups() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXStoreTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: tempDir))
        let group = RepositoryGroup(name: "XCode", isExpanded: false, sortOrder: 0)
        store.groups = [group]

        let repoA = SavedRepository(name: "Alpha", path: "/tmp/a", groupId: nil, isPinned: true)
        let repoB = SavedRepository(name: "Beta", path: "/tmp/b", groupId: nil, isPinned: false)
        let repoC = SavedRepository(name: "Gamma", path: "/tmp/c", groupId: group.id, isPinned: false)
        store.repositories = [repoA, repoB, repoC]

        // Move pinned ungrouped repo into collapsed group -> unpins & auto-expands group
        store.moveRepository(repoA.id, toGroup: group.id, before: repoC.id, pin: false)
        #expect(store.groups[0].isExpanded == true)
        let movedA = store.repositories.first { $0.id == repoA.id }!
        #expect(movedA.groupId == group.id)
        #expect(movedA.isPinned == false)
        let idxA = store.repositories.firstIndex { $0.id == repoA.id }!
        let idxC = store.repositories.firstIndex { $0.id == repoC.id }!
        #expect(idxA < idxC)

        // Move back out to ungrouped
        store.moveRepository(repoA.id, toGroup: nil)
        #expect(store.repositories.first { $0.id == repoA.id }?.groupId == nil)
    }
}

struct LargeUntrackedDiffTests {
    @Test func truncatesLargeUntrackedFileFast() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXLargeDiff-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let largeFile = tempDir.appendingPathComponent("huge.html")
        let content = (1...5000).map { "<div>line \($0) content payload</div>" }.joined(separator: "\n") + "\n"
        try content.write(to: largeFile, atomically: true, encoding: .utf8)

        let files = GitService.diffUntracked(at: tempDir.path, filePath: "huge.html")
        #expect(files.count == 1)
        #expect(files[0].isBinary == false)
        #expect(files[0].isTruncated == true)
        #expect(files[0].hunks.count == 1)
        #expect(files[0].hunks[0].lines.count == 4000)
    }
}

@MainActor
struct AppStoreThemeTests {
    @Test func switchesAndPersistsThemeModes() {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXThemeTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = RepoStorePersistence(baseDirectory: tempDir)
        let store = AppStore(persistence: persistence)

        store.setThemeMode(.dark)
        #expect(store.settings.themeMode == .dark)
        #expect(persistence.loadSettings().themeMode == .dark)

        store.toggleDarkMode()
        #expect(store.settings.themeMode == .light)
        #expect(persistence.loadSettings().themeMode == .light)

        store.toggleDarkMode()
        #expect(store.settings.themeMode == .dark)

        store.setThemeMode(.system)
        #expect(store.settings.themeMode == .system)
    }
}

@MainActor
struct AppStoreTabsTests {
    @Test func managesOpenTabsPinningMRUAndPersistence() {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXTabsTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = RepoStorePersistence(baseDirectory: tempDir)
        let store = AppStore(persistence: persistence)
        let r1 = SavedRepository(name: "Frontend", path: "/tmp/fe")
        let r2 = SavedRepository(name: "Backend", path: "/tmp/be")
        let r3 = SavedRepository(name: "Mobile", path: "/tmp/mob")
        store.repositories = [r1, r2, r3]

        // Opening repos builds open tabs & MRU stack
        store.openRepository(r1.id)
        store.openRepository(r2.id)
        store.openRepository(r3.id)
        #expect(store.openTabRepoIds == [r1.id, r2.id, r3.id])
        #expect(store.recentRepoIds.first == r3.id)

        // switchToPreviousRepository toggles between most recent 2 repos
        store.switchToPreviousRepository()
        #expect(store.selectedDestination == .repository(r2.id))
        store.switchToPreviousRepository()
        #expect(store.selectedDestination == .repository(r3.id))

        // Pinning moves r3 to front
        store.togglePinTab(r3.id)
        #expect(store.pinnedTabRepoIds.contains(r3.id))
        #expect(store.openTabRepoIds.first == r3.id)

        // Persistence round-trip restores open & pinned tabs
        let reloaded = AppStore(persistence: persistence)
        #expect(reloaded.openTabRepoIds == store.openTabRepoIds)
        #expect(reloaded.pinnedTabRepoIds == [r3.id])

        // Workspace model is cached per repo
        let m1 = store.workspaceModel(for: r1)
        let m1Again = store.workspaceModel(for: r1)
        #expect(m1 === m1Again)

        // closeOtherTabs keeps active + pinned tabs
        store.openRepository(r1.id)
        store.closeOtherTabs(keeping: r1.id)
        #expect(store.openTabRepoIds.contains(r3.id))
        #expect(store.openTabRepoIds.contains(r1.id))
        #expect(!store.openTabRepoIds.contains(r2.id))

        // closeTab selects remaining tab
        store.closeTab(r1.id)
        #expect(store.selectedDestination == .repository(r3.id))
    }
}

@MainActor
struct MultiWindowTabTransferTests {
    @Test func defaultsWorkspaceToHistoryTab() {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXDefaultTab-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: tempDir))
        let repo = SavedRepository(name: "Demo", path: "/tmp/demo")
        let model = store.workspaceModel(for: repo)
        #expect(model.selectedTab == .history)
    }

    @Test func detachesTransfersReordersAndGuardsSecondaryWindowTabs() {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXMultiWin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: tempDir))
        let r1 = SavedRepository(name: "Alpha", path: "/tmp/alpha")
        let r2 = SavedRepository(name: "Beta", path: "/tmp/beta")
        let r3 = SavedRepository(name: "Gamma", path: "/tmp/gamma")
        store.repositories = [r1, r2, r3]

        let win1 = store.primarySession
        store.openRepository(r1.id, in: win1)
        store.openRepository(r2.id, in: win1)
        store.openRepository(r3.id, in: win1)
        let cachedR2 = store.workspaceModel(for: r2)

        // Reorder r3 before r1 inside Window 1
        store.reorderTab(r3.id, before: r1.id, in: win1)
        #expect(win1.openTabRepoIds == [r3.id, r1.id, r2.id])

        // Reorder r3 to end of unpinned group (before: nil)
        store.reorderTab(r3.id, before: nil, in: win1)
        #expect(win1.openTabRepoIds == [r1.id, r2.id, r3.id])

        // Respect pinned/unpinned group boundary when reordering to nil
        store.togglePinTab(r1.id, in: win1)
        #expect(win1.openTabRepoIds == [r1.id, r2.id, r3.id])
        store.togglePinTab(r2.id, in: win1)
        #expect(win1.openTabRepoIds == [r1.id, r2.id, r3.id])
        store.reorderTab(r1.id, before: nil, in: win1)
        #expect(win1.openTabRepoIds == [r2.id, r1.id, r3.id])
        // Unpin back so remaining assertions stay on unpinned tabs
        store.togglePinTab(r1.id, in: win1)
        store.togglePinTab(r2.id, in: win1)
        store.reorderTab(r1.id, before: r2.id, in: win1)
        store.reorderTab(r3.id, before: nil, in: win1)
        #expect(win1.openTabRepoIds == [r1.id, r2.id, r3.id])
        store.reorderTab(r3.id, before: r1.id, in: win1)
        #expect(win1.openTabRepoIds == [r3.id, r1.id, r2.id])

        // Tear off r2 into Window 2
        let win2Id = store.detachTabToNewWindow(r2.id, from: win1.id)
        #expect(win2Id != nil)
        guard let win2 = win2Id.flatMap({ store.session(for: $0) }) else { return }
        #expect(!win2.isPrimary)
        #expect(win2.openTabRepoIds == [r2.id])
        #expect(!win1.openTabRepoIds.contains(r2.id))
        // Shared workspace cache is preserved across windows
        #expect(store.workspaceModel(for: r2) === cachedR2)

        // Guard prevents detaching sole tab of secondary window
        #expect(store.detachTabToNewWindow(r2.id, from: win2.id) == nil)

        // Transfer r1 from Window 1 into Window 2
        store.transferTab(r1.id, from: win1.id, to: win2.id, before: r2.id)
        #expect(win2.openTabRepoIds == [r1.id, r2.id])
        #expect(!win1.openTabRepoIds.contains(r1.id))

        // Transfer duplicate r1 within Window 2 does not duplicate
        store.transferTab(r1.id, from: win2.id, to: win2.id, before: nil)
        #expect(win2.openTabRepoIds.filter { $0 == r1.id }.count == 1)

        // Payload codec round-trip
        let encoded = TabDragPayload.encode(sessionId: win1.id, repoId: r3.id)
        let decoded = TabDragPayload.decode(encoded)
        #expect(decoded?.sourceSessionId == win1.id)
        #expect(decoded?.repoId == r3.id)

        let sidebarDecoded = TabDragPayload.decode(r3.id.uuidString)
        #expect(sidebarDecoded?.sourceSessionId == nil)
        #expect(sidebarDecoded?.repoId == r3.id)
    }
}

@MainActor
struct AppLanguageSettingsTests {
    @Test func switchesPersistsAndDecodesLegacySettings() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXLangTest-\(UUID().uuidString)", isDirectory: true)
        defer {
            L10n.current = .zhHans
            try? FileManager.default.removeItem(at: tempDir)
        }

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let persistence = RepoStorePersistence(baseDirectory: tempDir)

        // Default language is Simplified Chinese
        let initialStore = AppStore(persistence: persistence)
        #expect(initialStore.settings.language == .zhHans)
        #expect(L10n.current == .zhHans)

        // Switch to English and verify persistence + L10n sync
        initialStore.setLanguage(.en)
        #expect(initialStore.settings.language == .en)
        #expect(L10n.current == .en)
        #expect(persistence.loadSettings().language == .en)

        // Switch back to Chinese and verify persistence + L10n sync
        initialStore.setLanguage(.zhHans)
        #expect(initialStore.settings.language == .zhHans)
        #expect(L10n.current == .zhHans)
        #expect(persistence.loadSettings().language == .zhHans)

        // Legacy settings.json without `language` field decodes cleanly without losing existing prefs
        let legacyJSON = """
        {
            "themeMode": "dark",
            "autoRefreshEnabled": false,
            "showCompactDashboard": true
        }
        """
        let settingsURL = tempDir.appendingPathComponent("settings.json")
        try Data(legacyJSON.utf8).write(to: settingsURL)

        let decodedLegacy = persistence.loadSettings()
        #expect(decodedLegacy.themeMode == .dark)
        #expect(decodedLegacy.autoRefreshEnabled == false)
        #expect(decodedLegacy.showCompactDashboard == true)
        #expect(decodedLegacy.language == .zhHans)

        // DateDisplay emits localized month and full date strings
        let sampleDate = Date(timeIntervalSince1970: 1_705_276_800) // 2024-01-15 UTC
        #expect(DateDisplay.monthLabel(from: sampleDate, language: .zhHans).contains("月"))
        #expect(DateDisplay.monthLabel(from: sampleDate, language: .en) == "Jan")
        #expect(DateDisplay.fullDateString(from: sampleDate, language: .zhHans).contains("年"))
        #expect(DateDisplay.fullDateString(from: sampleDate, language: .en).contains("2024"))
    }
}

@MainActor
struct RepoCustomIconTests {
    private func makeTestPNG(width: Int, height: Int, color: NSColor, at url: URL) throws {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw RepoIconError.encodingFailed
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw RepoIconError.encodingFailed
        }
        try data.write(to: url)
    }

    @Test func setsReplacesResetsAndCleansUpCustomRepositoryIcons() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXIconTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = RepoStorePersistence(baseDirectory: tempDir)

        // Legacy repositories.json without `iconFileName` decodes cleanly with nil icon
        let repoId = UUID()
        let legacyCatalogJSON = """
        {
            "groups": [],
            "repositories": [
                {
                    "id": "\(repoId.uuidString)",
                    "name": "LegacyRepo",
                    "path": "/tmp/legacy-repo",
                    "accentIndex": 2,
                    "addedAt": "2024-01-15T00:00:00Z",
                    "isPinned": false
                }
            ]
        }
        """
        try Data(legacyCatalogJSON.utf8).write(to: tempDir.appendingPathComponent("repositories.json"))
        let store = AppStore(persistence: persistence)
        #expect(store.repositories.count == 1)
        #expect(store.repositories[0].iconFileName == nil)

        // Prepare cached workspace model to verify live sync
        let workspace = store.workspaceModel(for: store.repositories[0])
        #expect(workspace.repository.iconFileName == nil)

        // 1. Set large 512x384 icon -> resized to <= 256px max dimension and persisted
        let src1 = tempDir.appendingPathComponent("src1.png")
        try makeTestPNG(width: 512, height: 384, color: .systemBlue, at: src1)
        store.setRepositoryIcon(for: repoId, from: src1)

        let firstFileName = try #require(store.repositories[0].iconFileName)
        let firstPath = try #require(store.iconPath(for: store.repositories[0]))
        #expect(FileManager.default.fileExists(atPath: firstPath))
        #expect(workspace.repository.iconFileName == firstFileName)
        #expect(persistence.loadCatalog().repositories[0].iconFileName == firstFileName)

        let cachedImage = try #require(RepoIconCache.shared.image(for: firstPath))
        let rep = try #require(cachedImage.representations.first)
        #expect(max(rep.pixelsWide, rep.pixelsHigh) == 256)
        #expect(rep.pixelsWide == 256)
        #expect(rep.pixelsHigh == 192)

        // 2. Replace icon -> new filename created, old file removed
        let src2 = tempDir.appendingPathComponent("src2.png")
        try makeTestPNG(width: 128, height: 128, color: .systemOrange, at: src2)
        store.setRepositoryIcon(for: repoId, from: src2)

        let secondFileName = try #require(store.repositories[0].iconFileName)
        let secondPath = try #require(store.iconPath(for: store.repositories[0]))
        #expect(secondFileName != firstFileName)
        #expect(!FileManager.default.fileExists(atPath: firstPath))
        #expect(FileManager.default.fileExists(atPath: secondPath))
        #expect(workspace.repository.iconFileName == secondFileName)

        // 3. Reset icon -> clears iconFileName and deletes file
        store.resetRepositoryIcon(for: repoId)
        #expect(store.repositories[0].iconFileName == nil)
        #expect(workspace.repository.iconFileName == nil)
        #expect(!FileManager.default.fileExists(atPath: secondPath))

        // 4. Removing repository deletes custom icon file on disk
        store.setRepositoryIcon(for: repoId, from: src2)
        let thirdPath = try #require(store.iconPath(for: store.repositories[0]))
        #expect(FileManager.default.fileExists(atPath: thirdPath))
        store.removeRepository(repoId)
        #expect(!FileManager.default.fileExists(atPath: thirdPath))
    }
}

@MainActor
struct WorkspaceAutoRefreshTests {
    @Test func classifiesDirectoryWatcherPathsAccurately() {
        let root = "/tmp/sample-repo"
        let externalGitDir = "/tmp/main-repo/.git/worktrees/sample-repo"

        // Ignored noise files
        #expect(DirectoryWatcher.classify(paths: [
            "\(root)/.DS_Store",
            "\(root)/.git/index.lock",
            "\(root)/.git/HEAD.lock",
            "\(root)/.git/objects/ab/123456",
            "\(root)/.git/fsmonitor--daemon/cookies/1"
        ]).isEmpty)

        // Worktree files & index
        #expect(DirectoryWatcher.classify(paths: [
            "\(root)/Sources/App.swift"
        ]) == .worktree)
        #expect(DirectoryWatcher.classify(paths: [
            "\(root)/.git/index"
        ]) == .worktree)

        // Git metadata / refs
        #expect(DirectoryWatcher.classify(paths: [
            "\(root)/.git/HEAD"
        ]) == .gitMetadata)
        #expect(DirectoryWatcher.classify(paths: [
            "\(root)/.git/refs/heads/main"
        ]) == .gitMetadata)
        #expect(DirectoryWatcher.classify(paths: [
            "\(root)/.git/packed-refs"
        ]) == .gitMetadata)
        #expect(DirectoryWatcher.classify(paths: [
            "\(root)/.git/logs/HEAD"
        ]) == .gitMetadata)

        // External worktree gitDir
        #expect(DirectoryWatcher.classify(
            paths: ["\(externalGitDir)/refs/heads/feat"],
            gitDirPath: externalGitDir
        ) == .gitMetadata)
        #expect(DirectoryWatcher.classify(
            paths: ["\(externalGitDir)/index.lock"],
            gitDirPath: externalGitDir
        ).isEmpty)

        // Mixed paths merge cleanly into both flags
        #expect(DirectoryWatcher.classify(paths: [
            "\(root)/README.md",
            "\(root)/.git/refs/heads/main"
        ]) == [.worktree, .gitMetadata])
    }

    @Test func syncsExternalCommitAndPreservesSelectedCommit() async throws {
        let tempBase = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXAutoRefresh-\(UUID().uuidString)", isDirectory: true)
        let repoURL = tempBase.appendingPathComponent("repo", isDirectory: true)
        let storeURL = tempBase.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let repoPath = repoURL.path
        _ = try await GitRunner.shared.run(args: ["init", "-b", "main"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.name", "Tester"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.email", "tester@example.com"], in: repoPath)

        // Commit 1
        try "v1\n".write(to: repoURL.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "file.txt"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "first commit"], in: repoPath)

        // Commit 2
        try "v2\n".write(to: repoURL.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "file.txt"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "second commit"], in: repoPath)

        let persistence = RepoStorePersistence(baseDirectory: storeURL)
        let store = AppStore(persistence: persistence)
        let savedRepo = SavedRepository(name: "AutoRefreshRepo", path: repoPath)
        let model = RepositoryWorkspaceModel(repository: savedRepo, appStore: store)
        defer { model.stopWatching() }

        await model.loadInitial()
        #expect(model.commits.count == 2)
        #expect(GitService.resolveGitDirectory(at: repoPath)?.hasSuffix("/.git") == true)

        // Explicitly select the older first commit so we can verify selection preservation.
        let olderCommit = try #require(model.commits.last)
        #expect(olderCommit.subject == "first commit")
        model.selectCommit(olderCommit)
        #expect(model.selectedCommit?.hash == olderCommit.hash)

        // Simulate external terminal commit + new branch outside GitX.
        try "v3\n".write(to: repoURL.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "file.txt"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "third external commit"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["branch", "feat/external"], in: repoPath)

        // Force sync detects external commit & branch while preserving selected commit.
        await model.syncIfStale(force: true)
        #expect(model.commits.count == 3)
        #expect(model.commits.first?.subject == "third external commit")
        #expect(model.branches.contains { $0.name == "feat/external" })
        #expect(model.selectedCommit?.hash == olderCommit.hash)

        // Immediate non-forced sync hits cooldown and keeps state intact.
        await model.syncIfStale(force: false, cooldown: 60)
        #expect(model.commits.count == 3)
        #expect(model.selectedCommit?.hash == olderCommit.hash)
    }
}

struct ChangeListTests {
    private func makeChange(_ path: String, staged: Bool = false, unstaged: Bool = true, untracked: Bool = false) -> GitFileChange {
        GitFileChange(
            path: path,
            oldPath: nil,
            indexKind: staged ? .modified : nil,
            workTreeKind: untracked ? .untracked : (unstaged ? .modified : nil),
            isStaged: staged,
            isUnstaged: unstaged,
            isUntracked: untracked,
            isConflicted: false
        )
    }

    @Test func reconcilerNormalizesAssignsProtectsAndMovesFiles() {
        let defaultId = UUID()
        let featureId = UUID()
        let protectedId = UUID()

        // Intentionally messy state: no active flag, duplicate path between regular and protected,
        // and a legacy untracked path ("new.swift") stuck inside the default list.
        let messy = RepoChangeListState(lists: [
            ChangeList(id: defaultId, name: "", isDefault: true, isActive: false, filePaths: ["shared.cfg", "stale.swift", "new.swift"]),
            ChangeList(id: featureId, name: "Feature", isDefault: false, isActive: false, filePaths: ["a.swift", "clean.swift"]),
            ChangeList(id: protectedId, name: "Do Not Commit", isDefault: false, isActive: false, isExcludedFromCommit: true, filePaths: ["shared.cfg", "local.env"])
        ])

        let currentChanges = [
            makeChange("shared.cfg"),
            makeChange("a.swift"),
            makeChange("tracked_new.swift"),
            makeChange("new.swift", untracked: true)
        ]

        let reconciled = ChangeListReconciler.reconcile(state: messy, currentChanges: currentChanges)

        // Default becomes active when none was active.
        let defaultList = reconciled.lists.first { $0.id == defaultId }!
        let featureList = reconciled.lists.first { $0.id == featureId }!
        let protectedList = reconciled.lists.first { $0.id == protectedId }!

        #expect(defaultList.isActive)
        // Protected list wins duplicate ownership and remembers clean paths ("local.env").
        #expect(protectedList.filePaths == ["shared.cfg", "local.env"])
        // Regular lists drop clean paths ("stale.swift", "clean.swift").
        #expect(!defaultList.filePaths.contains("shared.cfg"))
        #expect(!defaultList.filePaths.contains("stale.swift"))
        // Tracked changes auto-land in active default list; untracked files stay in Unversioned Files.
        #expect(defaultList.filePaths == ["tracked_new.swift"])
        #expect(featureList.filePaths == ["a.swift"])
        let unversioned = ChangeListReconciler.unversionedChanges(state: reconciled, currentChanges: currentChanges)
        #expect(unversioned.map(\.path) == ["new.swift"])

        // When local.env is modified again later (even as untracked), it stays in protectedList.
        let laterChanges = currentChanges + [makeChange("local.env", untracked: true)]
        let reconciledLater = ChangeListReconciler.reconcile(state: reconciled, currentChanges: laterChanges)
        #expect(reconciledLater.lists.first { $0.id == protectedId }?.filePaths == ["shared.cfg", "local.env"])
        #expect(reconciledLater.lists.first { $0.id == defaultId }?.filePaths == ["tracked_new.swift"])
        let laterUnversioned = ChangeListReconciler.unversionedChanges(state: reconciledLater, currentChanges: laterChanges)
        #expect(laterUnversioned.map(\.path) == ["new.swift"])

        // Move untracked file from Unversioned into feature list, then unassign back to Unversioned.
        let activeFeature = ChangeListReconciler.setActive(listId: featureId, in: reconciledLater)
        #expect(activeFeature.lists.first { $0.id == featureId }?.isActive == true)

        let moved = ChangeListReconciler.moveFiles(["new.swift"], to: featureId, in: activeFeature)
        #expect(moved.lists.first { $0.id == featureId }?.filePaths.contains("new.swift") == true)
        #expect(ChangeListReconciler.unversionedChanges(state: moved, currentChanges: laterChanges).isEmpty)

        let unassigned = ChangeListReconciler.unassignFiles(["new.swift"], in: moved)
        #expect(unassigned.lists.first { $0.id == featureId }?.filePaths.contains("new.swift") == false)
        #expect(ChangeListReconciler.unversionedChanges(state: unassigned, currentChanges: laterChanges).map(\.path) == ["new.swift"])

        let deleted = ChangeListReconciler.deleteList(listId: featureId, in: moved)
        #expect(deleted.lists.count == 2)
        let afterDefault = deleted.lists.first { $0.id == defaultId }!
        #expect(afterDefault.isActive)
        #expect(afterDefault.filePaths.contains("a.swift"))
        #expect(afterDefault.filePaths.contains("new.swift"))
        #expect(afterDefault.filePaths.contains("tracked_new.swift"))

        // Deleting default list is a no-op.
        let deleteDefaultAttempt = ChangeListReconciler.deleteList(listId: defaultId, in: deleted)
        #expect(deleteDefaultAttempt.lists.count == 2)

        // Pruning clean remembered paths removes only clean paths from protected list.
        let pruned = ChangeListReconciler.pruneCleanRememberedPaths(
            listId: protectedId,
            currentPathSet: Set(currentChanges.map(\.path)),
            in: deleted
        )
        #expect(pruned.lists.first { $0.id == protectedId }?.filePaths == ["shared.cfg"])
    }

    @Test func persistsChangeListStateAndBackwardCompatibleSettings() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitXChangeListPersist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = RepoStorePersistence(baseDirectory: tempDir)
        let repoId = UUID()

        // Default when missing.
        let initial = persistence.loadChangeListState(for: repoId)
        #expect(initial.lists.count == 1)
        #expect(initial.lists[0].isDefault)
        #expect(initial.lists[0].isActive)

        // Round-trip save/load/delete.
        let protectedList = ChangeList(
            name: "Local Config",
            comment: "Never commit",
            accentIndex: 2,
            isDefault: false,
            isActive: false,
            isExcludedFromCommit: true,
            filePaths: ["config/local.yml"],
            isCollapsed: true
        )
        let state = RepoChangeListState(lists: [initial.lists[0], protectedList])
        persistence.saveChangeListState(state, for: repoId)
        let reloaded = persistence.loadChangeListState(for: repoId)
        #expect(reloaded == ChangeListReconciler.normalize(state))

        persistence.deleteChangeListState(for: repoId)
        let afterDelete = persistence.loadChangeListState(for: repoId)
        #expect(afterDelete.lists.count == 1)

        // Legacy AppSettings JSON without changesViewMode or useChangesTreeView decodes to defaults.
        let legacyJSON = #"{"themeMode":"dark","autoRefreshEnabled":true,"language":"en"}"#
        let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.themeMode == .dark)
        #expect(decodedLegacy.language == .en)
        #expect(decodedLegacy.changesViewMode == .changelists)
        #expect(decodedLegacy.useChangesTreeView == false)

        // Modern AppSettings round-trips .staging and useChangesTreeView = true.
        var modern = decodedLegacy
        modern.changesViewMode = .staging
        modern.useChangesTreeView = true
        let encodedModern = try JSONEncoder().encode(modern)
        let decodedModern = try JSONDecoder().decode(AppSettings.self, from: encodedModern)
        #expect(decodedModern.changesViewMode == .staging)
        #expect(decodedModern.useChangesTreeView == true)
    }

    @Test func buildsCollapsibleFileTreeFromChangedFilesOnly() {
        let changed = [
            makeChange("hc-bootstrap/src/main/java/App.java"),
            makeChange("hc-bootstrap/src/main/resources/application-dev.yml"),
            makeChange("hc-bootstrap/src/main/resources/new-config.yml", untracked: true)
        ]

        let expanded = FlatFileTreeRow.flatten(
            changes: changed,
            staged: false,
            collapsedDirectories: [],
            scopeKey: "cl:main"
        )
        // Contains only changed/added files and their ancestor directories.
        let dirRows = expanded.filter(\.isDirectory)
        let fileRows = expanded.filter { !$0.isDirectory }
        #expect(fileRows.count == 3)
        #expect(dirRows.map(\.name) == ["hc-bootstrap", "src", "main", "java", "resources"])

        let resourcesDir = dirRows.first { $0.name == "resources" }!
        #expect(resourcesDir.descendantFilePaths.count == 2)
        #expect(resourcesDir.collapseKey == "cl:main::hc-bootstrap/src/main/resources")

        // Collapsing "resources" under scope "cl:main" hides its 2 child files.
        let collapsed = FlatFileTreeRow.flatten(
            changes: changed,
            staged: false,
            collapsedDirectories: [resourcesDir.collapseKey],
            scopeKey: "cl:main"
        )
        #expect(collapsed.filter { !$0.isDirectory }.count == 1)
        #expect(collapsed.first { $0.collapseKey == resourcesDir.collapseKey }?.isCollapsed == true)

        // Same directory under a different scopeKey remains expanded.
        let otherScope = FlatFileTreeRow.flatten(
            changes: changed,
            staged: false,
            collapsedDirectories: [resourcesDir.collapseKey],
            scopeKey: "cl:other"
        )
        #expect(otherScope.filter { !$0.isDirectory }.count == 3)
    }

    @Test func gitServiceCommitsAndStashesSelectedChangelistFilesOnly() async throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitXChangeListGit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBase, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let repoPath = tempBase.path
        _ = try await GitRunner.shared.run(args: ["init", "-b", "main"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.name", "Tester"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.email", "tester@example.com"], in: repoPath)

        try "a-v1\n".write(to: tempBase.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "b-v1\n".write(to: tempBase.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try "del-v1\n".write(to: tempBase.appendingPathComponent("del.txt"), atomically: true, encoding: .utf8)
        try "staged-v1\n".write(to: tempBase.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "."], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "initial"], in: repoPath)

        // Modify a.txt, b.txt, delete del.txt, add new.txt, and stage staged.txt separately.
        try "a-v2\n".write(to: tempBase.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "b-v2\n".write(to: tempBase.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: tempBase.appendingPathComponent("del.txt"))
        try "new-v1\n".write(to: tempBase.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        try "staged-v2\n".write(to: tempBase.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "staged.txt"], in: repoPath)

        let statusBefore = try await GitService.workingChanges(at: repoPath)
        let byPath = Dictionary(uniqueKeysWithValues: statusBefore.changes.map { ($0.path, $0) })

        let selected = try [
            #require(byPath["a.txt"]),
            #require(byPath["del.txt"]),
            #require(byPath["new.txt"])
        ]

        // diffAgainstHead & diffRawForFiles include both tracked and untracked files.
        let headDiffA = try await GitService.diffAgainstHead(at: repoPath, file: #require(byPath["a.txt"]))
        #expect(headDiffA.count == 1)
        let rawSelected = try await GitService.diffRawForFiles(at: repoPath, files: selected)
        #expect(rawSelected.contains("a.txt"))
        #expect(rawSelected.contains("del.txt"))
        #expect(rawSelected.contains("new.txt"))
        #expect(!rawSelected.contains("b.txt"))

        // Commit only the selected changelist files.
        try await GitService.commitSelectedFiles(at: repoPath, files: selected, message: "feat: partial changelist commit")

        let showRes = try await GitRunner.shared.run(args: ["show", "--name-status", "--format=", "HEAD"], in: repoPath)
        let committedText = showRes.stdout
        #expect(committedText.contains("a.txt"))
        #expect(committedText.contains("del.txt"))
        #expect(committedText.contains("new.txt"))
        #expect(!committedText.contains("b.txt"))
        #expect(!committedText.contains("staged.txt"))

        // b.txt remains unstaged and staged.txt remains staged.
        let statusAfterCommit = try await GitService.workingChanges(at: repoPath)
        let afterMap = Dictionary(uniqueKeysWithValues: statusAfterCommit.changes.map { ($0.path, $0) })
        #expect(afterMap["b.txt"]?.isUnstaged == true)
        #expect(afterMap["staged.txt"]?.isStaged == true)

        // Stash only b.txt; staged.txt must remain untouched.
        try await GitService.stashFiles(at: repoPath, filePaths: ["b.txt"], message: "Feature B WIP", includeUntracked: true)
        let statusAfterStash = try await GitService.workingChanges(at: repoPath)
        let afterStashMap = Dictionary(uniqueKeysWithValues: statusAfterStash.changes.map { ($0.path, $0) })
        #expect(afterStashMap["b.txt"] == nil)
        #expect(afterStashMap["staged.txt"]?.isStaged == true)

        let stashes = try await GitService.stashes(at: repoPath)
        #expect(stashes.count == 1)
        #expect(stashes[0].message.contains("Feature B WIP"))
    }

    @Test func generatesUnifiedPatchForTrackedAndUntrackedFiles() async throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitXPatchTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBase, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let repoPath = tempBase.path
        _ = try await GitRunner.shared.run(args: ["init", "-b", "main"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.name", "Tester"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.email", "tester@example.com"], in: repoPath)

        try "hello\n".write(to: tempBase.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "tracked.txt"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "initial"], in: repoPath)

        try "hello world\n".write(to: tempBase.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try "brand new\nline 2\n".write(to: tempBase.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)

        let working = try await GitService.workingChanges(at: repoPath)
        let patch = try await GitService.generatePatch(at: repoPath, files: working.changes)

        #expect(patch.contains("diff --git a/tracked.txt b/tracked.txt"))
        #expect(patch.contains("-hello"))
        #expect(patch.contains("+hello world"))
        #expect(patch.contains("diff --git a/added.txt b/added.txt"))
        #expect(patch.contains("new file mode 100644"))
        #expect(patch.contains("+brand new"))
        #expect(patch.contains("+line 2"))
        #expect(patch.hasSuffix("\n"))
    }

    @Test @MainActor func exclusiveChangelistSelectionAndDraftMessageSync() async throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitXChangeListWorkflow-\(UUID().uuidString)", isDirectory: true)
        let repoURL = tempBase.appendingPathComponent("repo", isDirectory: true)
        let storeURL = tempBase.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let repoPath = repoURL.path
        _ = try await GitRunner.shared.run(args: ["init", "-b", "main"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.name", "Tester"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.email", "tester@example.com"], in: repoPath)

        try "dev: true\n".write(to: repoURL.appendingPathComponent("application-dev.yml"), atomically: true, encoding: .utf8)
        try "class Service {}\n".write(to: repoURL.appendingPathComponent("Service.java"), atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "."], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "initial"], in: repoPath)

        try "dev: local-debug\n".write(to: repoURL.appendingPathComponent("application-dev.yml"), atomically: true, encoding: .utf8)
        try "class Service { void run() {} }\n".write(to: repoURL.appendingPathComponent("Service.java"), atomically: true, encoding: .utf8)

        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: storeURL))
        let repo = SavedRepository(name: "Demo", path: repoPath)
        let model = RepositoryWorkspaceModel(repository: repo, appStore: store)
        defer { model.stopWatching() }

        await model.loadInitial()
        #expect(model.changes.count == 2)

        // Create "需求一" moving Service.java -> exclusively selects 需求一 & prefills commitSummary
        model.createChangeList(
            name: "需求一",
            comment: "",
            accentIndex: 1,
            setActive: false,
            excludeFromCommit: false,
            initialPaths: ["Service.java"]
        )
        #expect(model.selectedFilesForChangeListCommit.map(\.path) == ["Service.java"])
        #expect(model.selectedCommitChangeList?.name == "需求一")
        #expect(model.commitSummary == "需求一")

        // Customize draft for 需求一, then exclusively select default changelist -> saves draft & bumps focus token
        model.commitSummary = "feat(service): 实现需求一"
        model.commitBody = "- 新增 run 方法"
        let focusBefore = model.commitComposerFocusToken
        let defaultSection = try #require(model.changeListSections.first { $0.list.isDefault })
        let featureSection = try #require(model.changeListSections.first { $0.list.name == "需求一" })

        model.selectOnlyChangeListForCommit(defaultSection, focusComposer: true)
        #expect(model.commitComposerFocusToken == focusBefore + 1)
        #expect(model.selectedFilesForChangeListCommit.map(\.path) == ["application-dev.yml"])
        #expect(model.selectedCommitChangeList?.isDefault == true)
        #expect(model.commitSummary == "")

        // Switching back to 需求一 restores its draft
        model.selectOnlyChangeListForCommit(featureSection, focusComposer: true)
        #expect(model.selectedFilesForChangeListCommit.map(\.path) == ["Service.java"])
        #expect(model.commitSummary == "feat(service): 实现需求一")
        #expect(model.commitBody == "- 新增 run 方法")

        // Creating a changelist with a multi-line comment prefills summary + body
        model.createChangeList(
            name: "需求二",
            comment: "fix(config): 调整配置\n详细说明",
            accentIndex: 3,
            setActive: false,
            excludeFromCommit: false,
            initialPaths: ["application-dev.yml"]
        )
        #expect(model.selectedCommitChangeList?.name == "需求二")
        #expect(model.commitSummary == "fix(config): 调整配置")
        #expect(model.commitBody == "详细说明")
    }
}

struct AppUpdateServiceTests {
    @Test func streamsBinaryDownloadAndReportsBytesBeforeCompletion() async throws {
        let demo = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateDemo-\(UUID())")
        try FileManager.default.createDirectory(at: demo, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: demo) }
        let destination = demo.appendingPathComponent("Demo.zip")
        var data = Data(repeating: 0xff, count: 240_000)
        data.append(contentsOf: [0x00, 0x1b, 0x0d, 0x0a])
        let (updates, progress) = AsyncStream<Int64>.makeStream()

        // A local binary producer exercises exactly the same pipe as gh, offline.
        let result = try await GitRunner.shared.run(
            args: [], in: demo.path, stdinData: data, executableOverride: "/bin/cat"
        ) { input in
            try AppUpdateService.writeDownload(from: input, to: destination) { written in
                progress.yield(written)
            }
        }
        progress.finish()
        var counts = [Int64]()
        for await count in updates { counts.append(count) }
        #expect(result.stdout.isEmpty)
        #expect(try Data(contentsOf: destination) == data)
        #expect(counts.count >= 2)
        #expect((counts.first ?? 0) > 0)
        #expect(counts.last == Int64(data.count))
        #expect(zip(counts, counts.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func downloadWriteFailureDoesNotReplaceAnExistingFile() async throws {
        let demo = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateDemo-\(UUID())")
        try FileManager.default.createDirectory(at: demo, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: demo) }
        let destination = demo.appendingPathComponent("Demo.zip")
        let original = Data("original".utf8)
        try original.write(to: destination)
        await #expect(throws: CocoaError.self) {
            _ = try await GitRunner.shared.run(args: ["sample"], in: demo.path, executableOverride: "/bin/echo") { input in
                try AppUpdateService.writeDownload(from: input, to: destination) { _ in
                    Issue.record("A failed write must not report progress")
                }
            }
        }
        #expect(try Data(contentsOf: destination) == original)
    }

    @Test func downloadProgressDistinguishesConnectingAndUnknownSizes() {
        let waiting = UpdateDownloadProgress(written: 0, total: 6_000_000)
        #expect(waiting.fraction == nil)
        #expect(waiting.percent == nil)
        #expect(waiting.status(language: .zhHans) == "正在连接…")
        #expect(waiting.sizeDescription(language: .en)?.contains("Zero") == false)
        let unknown = UpdateDownloadProgress(written: 4096, total: -1)
        #expect(unknown.fraction == nil)
        #expect(unknown.sizeDescription(language: .zhHans)?.contains("已下载") == true)
        #expect(UpdateDownloadProgress(written: 1, total: 5000).percent == "<1%")
        #expect(UpdateDownloadProgress(written: 1, total: 4).percent == "25%")
        #expect(UpdateDownloadProgress(written: 29, total: 100).percent == "29%")
        #expect(UpdateDownloadProgress(written: 999, total: 1000).percent == "99%")
        #expect(UpdateDownloadProgress(written: 1000, total: 1000).percent == "100%")
    }

    @Test func parsesAndComparesSemanticVersions() throws {
        let v011 = try #require(AppVersion("v0.1.1"))
        let v011Plain = try #require(AppVersion("0.1.1"))
        let v012 = try #require(AppVersion("v0.1.2"))
        let v0110 = try #require(AppVersion("0.1.10"))
        let v020Beta1 = try #require(AppVersion("0.2.0-beta.1"))
        let v020Beta2 = try #require(AppVersion("0.2.0-beta.2"))
        let v020 = try #require(AppVersion("0.2.0"))
        let v12 = try #require(AppVersion("1.2"))
        let v120 = try #require(AppVersion("1.2.0+build.42"))

        #expect(v011 == v011Plain)
        #expect(v011 < v012)
        #expect(v012 < v0110)
        #expect(v020Beta1 < v020Beta2)
        #expect(v020Beta2 < v020)
        #expect(v0110 < v020Beta1)
        #expect(v12 == v120)
        #expect(v011.normalizedString == "0.1.1")
        #expect(v020Beta1.normalizedString == "0.2.0-beta.1")
        #expect(AppVersion("not-a-version") == nil)
        #expect(AppVersion("v") == nil)
    }

    @Test func parsesGitHubReleaseAndPrefersDMGAsset() throws {
        let validSHA = "822508f74984d5baadfb43cbf400000000000000000000000000000000abcdef"
        let json = """
        {
            "tag_name": "v0.1.2",
            "name": "GitX v0.1.2",
            "body": "- feat: auto updater\\n- fix: minor polish",
            "html_url": "https://github.com/lijun-muzi/GitX-Pro/releases/tag/v0.1.2",
            "published_at": "2026-12-22T08:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
                {
                    "name": "GitX-Pro-v0.1.2.dmg.blockmap",
                    "browser_download_url": "https://github.com/lijun-muzi/GitX-Pro/releases/download/v0.1.2/GitX-Pro-v0.1.2.dmg.blockmap",
                    "size": 1024,
                    "content_type": "application/octet-stream"
                },
                {
                    "name": "GitX-Pro-v0.1.2.zip",
                    "browser_download_url": "https://github.com/lijun-muzi/GitX-Pro/releases/download/v0.1.2/GitX-Pro-v0.1.2.zip",
                    "size": 5200000,
                    "content_type": "application/zip"
                },
                {
                    "name": "GitX-Pro-v0.1.2.dmg",
                    "browser_download_url": "https://github.com/lijun-muzi/GitX-Pro/releases/download/v0.1.2/GitX-Pro-v0.1.2.dmg",
                    "size": 5431234,
                    "content_type": "application/x-apple-diskimage",
                    "digest": "sha256:\(validSHA)"
                }
            ]
        }
        """

        let release = try AppUpdateService.parseRelease(data: Data(json.utf8))
        #expect(release.tagName == "v0.1.2")
        #expect(release.version == AppVersion("0.1.2"))
        #expect(release.assetName == "GitX-Pro-v0.1.2.dmg")
        #expect(release.isDMG == true)
        #expect(release.assetSize == 5_431_234)
        #expect(release.expectedSHA256 == validSHA)
        #expect(release.publishedAt != nil)
        #expect(release.notes.contains("auto updater"))
    }

    @Test func parsesSHA256DigestAndHashesTempFile() throws {
        let validUpper = "2CF24DBA5FB0A30E26E83B2AC5B9E29E1B161E5C1FA7425E73043362938B9824"
        let validLower = validUpper.lowercased()

        #expect(AppUpdateService.parseSHA256Digest("sha256:\(validUpper)") == validLower)
        #expect(AppUpdateService.parseSHA256Digest(validLower) == validLower)
        #expect(AppUpdateService.parseSHA256Digest("md5:abcdef") == nil)
        #expect(AppUpdateService.parseSHA256Digest("sha256:short") == nil)
        #expect(AppUpdateService.parseSHA256Digest(nil) == nil)

        let tempFile = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXHashTest-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tempFile) }
        try Data("hello".utf8).write(to: tempFile)

        let computed = try AppUpdateService.computeSHA256(of: tempFile)
        #expect(computed == validLower)
    }

    @Test func evaluatesInstallTargetsSafely() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXTargetTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Writable normal .app directory -> autoReplace
        let normalApp = tempDir.appendingPathComponent("GitX-Pro.app", isDirectory: true)
        let normalDecision = AppUpdateService.evaluateInstallTarget(currentBundleURL: normalApp)
        #expect(normalDecision == .autoReplace(targetAppURL: normalApp))

        // DerivedData build -> manualOpenDMG
        let derivedApp = URL(fileURLWithPath: "/Users/dev/Library/Developer/Xcode/DerivedData/GitX-abc/Build/Products/Debug/GitX-Pro.app")
        let derivedDecision = AppUpdateService.evaluateInstallTarget(currentBundleURL: derivedApp)
        if case .manualOpenDMG = derivedDecision {
            #expect(true)
        } else {
            Issue.record("Expected manualOpenDMG for DerivedData path, got \(derivedDecision)")
        }

        // Read-only /Volumes DMG mount -> falls back cleanly (autoReplace to /Applications if writable, otherwise manualOpenDMG)
        let volumeApp = URL(fileURLWithPath: "/Volumes/GitX/GitX-Pro.app")
        let volumeDecision = AppUpdateService.evaluateInstallTarget(currentBundleURL: volumeApp)
        if FileManager.default.isWritableFile(atPath: "/Applications") {
            #expect(volumeDecision == .autoReplace(targetAppURL: URL(fileURLWithPath: "/Applications/GitX-Pro.app")))
        } else if case .manualOpenDMG = volumeDecision {
            #expect(true)
        } else {
            Issue.record("Unexpected decision for /Volumes path: \(volumeDecision)")
        }
    }

    @Test @MainActor func persistsAndDecodesLegacyUpdateSettings() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXUpdateSettingsTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = RepoStorePersistence(baseDirectory: tempDir)
        let legacyJSON = """
        {
            "themeMode": "light",
            "autoRefreshEnabled": true
        }
        """
        try Data(legacyJSON.utf8).write(to: tempDir.appendingPathComponent("settings.json"))

        let decoded = persistence.loadSettings()
        #expect(decoded.autoCheckUpdates == true)
        #expect(decoded.skippedUpdateVersion == nil)

        let store = AppStore(persistence: persistence)
        store.setAutoCheckUpdates(false)
        store.skipUpdateVersion("0.1.9")

        let reloaded = persistence.loadSettings()
        #expect(reloaded.autoCheckUpdates == false)
        #expect(reloaded.skippedUpdateVersion == "0.1.9")
    }
}

@MainActor
struct WindowTitlebarZoomTests {
    @Test func maximizesRestoresClampsAndProvidesFallbackFrame() {
        let visible = NSRect(x: 0, y: 25, width: 1728, height: 1055)
        let normal = NSRect(x: 120, y: 90, width: 1320, height: 840)

        // Normal -> maximize to visibleFrame and store previous frame
        let maxResult = WindowTitlebarZoom.nextFrame(
            currentFrame: normal,
            visibleFrame: visible,
            savedRestoreFrame: nil
        )
        #expect(maxResult.targetFrame == visible)
        #expect(maxResult.newSavedRestoreFrame == normal)

        // Maximized with saved frame -> restore saved frame and clear cache
        let restoreResult = WindowTitlebarZoom.nextFrame(
            currentFrame: visible,
            visibleFrame: visible,
            savedRestoreFrame: normal
        )
        #expect(restoreResult.targetFrame == normal)
        #expect(restoreResult.newSavedRestoreFrame == nil)

        // Maximized without saved frame -> centered fallback inside visibleFrame
        let fallbackResult = WindowTitlebarZoom.nextFrame(
            currentFrame: visible,
            visibleFrame: visible,
            savedRestoreFrame: nil
        )
        #expect(fallbackResult.newSavedRestoreFrame == nil)
        #expect(visible.contains(fallbackResult.targetFrame))
        #expect(fallbackResult.targetFrame.width < visible.width)
        #expect(fallbackResult.targetFrame.height < visible.height)

        // Saved frame larger/outside a smaller screen -> clamped inside smaller visibleFrame
        let smallerVisible = NSRect(x: 0, y: 0, width: 1280, height: 760)
        let oversizedSaved = NSRect(x: 500, y: 300, width: 1440, height: 900)
        let clampedResult = WindowTitlebarZoom.nextFrame(
            currentFrame: smallerVisible,
            visibleFrame: smallerVisible,
            savedRestoreFrame: oversizedSaved
        )
        #expect(clampedResult.newSavedRestoreFrame == nil)
        #expect(smallerVisible.contains(clampedResult.targetFrame))
        #expect(clampedResult.targetFrame.width == 1280)
        #expect(clampedResult.targetFrame.height == 760)
    }
}

struct GlassContextMenuLayoutTests {
    @Test func flipsNearScreenEdgesAndKeepsContentInsideVisibleFrame() {
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 875)
        let size = NSSize(width: 260, height: 320)
        let inset: CGFloat = 22

        // Near bottom-right corner -> should flip left and upward inside visibleFrame
        let cornerFrame = GlassContextMenuLayout.panelFrame(
            anchorPoint: NSPoint(x: 1400, y: 120),
            contentSize: size,
            shadowInset: inset,
            visibleFrame: visible
        )
        let cornerContent = cornerFrame.insetBy(dx: inset, dy: inset)
        #expect(visible.contains(cornerContent))
        #expect(cornerContent.maxX <= 1400)
        #expect(cornerContent.minY >= 120)

        // Anchored button near bottom -> flips above button
        let buttonRect = NSRect(x: 340, y: 80, width: 22, height: 22)
        let anchoredFrame = GlassContextMenuLayout.panelFrame(
            anchorRect: buttonRect,
            contentSize: size,
            shadowInset: inset,
            visibleFrame: visible,
            alignTrailing: true
        )
        let anchoredContent = anchoredFrame.insetBy(dx: inset, dy: inset)
        #expect(visible.contains(anchoredContent))
        #expect(anchoredContent.minY >= buttonRect.maxY)

        // Submenu expansion preserves top edge when space allows and clamps when near bottom
        let initialFrame = GlassContextMenuLayout.panelFrame(
            anchorPoint: NSPoint(x: 300, y: 650),
            contentSize: NSSize(width: 260, height: 200),
            shadowInset: inset,
            visibleFrame: visible
        )
        let expandedFrame = GlassContextMenuLayout.resizedPanelFrame(
            currentFrame: initialFrame,
            newContentSize: NSSize(width: 260, height: 340),
            shadowInset: inset,
            visibleFrame: visible
        )
        #expect(expandedFrame.maxY == initialFrame.maxY)
        #expect(visible.contains(expandedFrame.insetBy(dx: inset, dy: inset)))
    }
}

struct WorkspaceLayoutMetricsTests {
    @Test func historyAndChangesFitWithinMinimumWindowWidthsEvenWithBothSidePanelsOpen() {
        let testCases: [(windowWidth: CGFloat, preferredSidebar: CGFloat)] = [
            (900, 272),
            (900, 360),
            (1020, 272),
            (1020, 360),
            (1280, 272),
            (1440, 360)
        ]

        for item in testCases {
            let sidebar = WorkspaceLayoutMetrics.effectiveSidebarWidth(
                preferredWidth: item.preferredSidebar,
                windowWidth: item.windowWidth
            )
            let workspaceWidth = item.windowWidth - sidebar
            let drawerTotal = WorkspaceLayoutMetrics.refDrawerWidth(for: workspaceWidth)
                + WorkspaceLayoutMetrics.refDrawerLeadingPadding
            let mainPaneWidth = workspaceWidth - drawerTotal

            let historyMinTotal = WorkspaceLayoutMetrics.historyDetailLeftMinWidth
                + WorkspaceLayoutMetrics.historyDetailRightMinWidth
                + 32 // outer horizontal padding
            let changesMinTotal = WorkspaceLayoutMetrics.changesLeftMinWidth
                + WorkspaceLayoutMetrics.changesRightMinWidth
            let branchesMinTotal = WorkspaceLayoutMetrics.branchesLeftMinWidth
                + WorkspaceLayoutMetrics.branchesRightMinWidth

            #expect(mainPaneWidth >= historyMinTotal)
            #expect(mainPaneWidth >= changesMinTotal)
            #expect(workspaceWidth >= branchesMinTotal)
        }
    }

    @Test func layoutRestoresUserPreferredWidthsOnWideWindows() {
        #expect(
            WorkspaceLayoutMetrics.effectiveSidebarWidth(preferredWidth: 320, windowWidth: 1440) == 320
        )
        #expect(WorkspaceLayoutMetrics.refDrawerWidth(for: 1000) == WorkspaceLayoutMetrics.refDrawerRegularWidth)
        #expect(WorkspaceLayoutMetrics.headerDensity(for: 1000) == .regular)
        #expect(WorkspaceLayoutMetrics.headerDensity(for: 780) == .compact)
        #expect(WorkspaceLayoutMetrics.headerDensity(for: 680) == .minimal)
        #expect(!WorkspaceLayoutMetrics.isHistoryCompact(for: 760))
        #expect(WorkspaceLayoutMetrics.isHistoryCompact(for: 580))
    }
}

struct BranchDrawerRefreshTests {
    @Test @MainActor func commitPushAndRefreshUpdateLocalBranchAheadCountWithoutOpeningBranchesTab() async throws {
        let tempBase = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXBranchDrawerRefresh-\(UUID().uuidString)", isDirectory: true)
        let remoteURL = tempBase.appendingPathComponent("remote.git", isDirectory: true)
        let repoURL = tempBase.appendingPathComponent("repo", isDirectory: true)
        let storeURL = tempBase.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let remotePath = remoteURL.path
        let repoPath = repoURL.path
        _ = try await GitRunner.shared.run(args: ["init", "--bare", "-b", "main"], in: remotePath)
        _ = try await GitRunner.shared.run(args: ["init", "-b", "main"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.name", "Tester"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.email", "tester@example.com"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["remote", "add", "origin", remotePath], in: repoPath)

        // Initial commit pushed with upstream tracking
        let fileURL = repoURL.appendingPathComponent("app.txt")
        try "v1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "app.txt"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "initial commit"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["push", "-u", "origin", "main"], in: repoPath)

        let store = AppStore(persistence: RepoStorePersistence(baseDirectory: storeURL))
        let savedRepo = SavedRepository(name: "BranchRefreshRepo", path: repoPath)
        let model = RepositoryWorkspaceModel(repository: savedRepo, appStore: store)
        defer { model.stopWatching() }

        // Keep default .history tab so metaLoadedOnce stays false initially
        #expect(model.selectedTab == .history)
        await model.loadInitial()
        #expect(model.localBranches.first(where: { $0.name == "main" })?.ahead == 0)

        // Modify, stage, and commit via workspace model without pushing
        try "v2\n".write(to: fileURL, atomically: true, encoding: .utf8)
        await model.refreshStatusAndChanges()
        model.setChangesViewMode(.staging)
        await model.stageAll()
        model.pushAfterCommit = false
        model.commitSummary = "local commit"
        await model.submitCommit()

        #expect(model.statusSummary.aheadCount == 1)
        #expect(model.localBranches.first(where: { $0.name == "main" })?.ahead == 1)

        // Push via workspace model without ever switching to .branches tab
        await model.push()
        #expect(model.statusSummary.aheadCount == 0)
        #expect(model.localBranches.first(where: { $0.name == "main" })?.ahead == 0)
        #expect(model.commits.first?.refs.contains { $0.name == "origin/main" } == true)

        // External commit without push -> refreshAll() while on .history updates branch ahead count
        try "v3\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "app.txt"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "external commit"], in: repoPath)
        await model.refreshAll()
        #expect(model.localBranches.first(where: { $0.name == "main" })?.ahead == 1)

        // External push -> refreshAll() while on .history clears branch ahead count
        _ = try await GitRunner.shared.run(args: ["push"], in: repoPath)
        await model.refreshAll()
        #expect(model.localBranches.first(where: { $0.name == "main" })?.ahead == 0)
    }
}

// MARK: - Git Worktree Tests

struct GitWorktreeParserTests {
    @Test func parsesPorcelainZWithAllWorktreeStates() {
        let raw = [
            "worktree /Users/dev/GitX",
            "HEAD 1111111111111111111111111111111111111111",
            "branch refs/heads/main",
            "",
            "worktree /Users/dev/my projects/GitX 中文工作树",
            "HEAD 2222222222222222222222222222222222222222",
            "branch refs/heads/feat/worktree-ui",
            "locked building release",
            "",
            "worktree /Users/dev/GitX-detached",
            "HEAD 3333333333333333333333333333333333333333",
            "detached",
            "locked",
            "prunable gitdir file points to non-existent location",
            "",
            "worktree /Users/dev/GitX-bare",
            "HEAD 0000000000000000000000000000000000000000",
            "bare",
            "prunable",
            ""
        ].joined(separator: "\0") + "\0"

        let parsed = GitService.parseWorktreeListPorcelain(
            raw,
            currentRepoPath: "/Users/dev/my projects/GitX 中文工作树",
            existsCheck: { !$0.contains("detached") }
        )

        #expect(parsed.count == 4)

        // Main worktree
        #expect(parsed[0].path == "/Users/dev/GitX")
        #expect(parsed[0].branch == "main")
        #expect(parsed[0].isMain == true)
        #expect(parsed[0].isCurrent == false)
        #expect(parsed[0].shortHash == "1111111")
        #expect(parsed[0].existsOnDisk == true)

        // Linked worktree with spaces, Chinese characters, and lock reason
        #expect(parsed[1].path == "/Users/dev/my projects/GitX 中文工作树")
        #expect(parsed[1].branch == "feat/worktree-ui")
        #expect(parsed[1].isMain == false)
        #expect(parsed[1].isCurrent == true)
        #expect(parsed[1].isLocked == true)
        #expect(parsed[1].lockReason == "building release")
        #expect(parsed[1].isPrunable == false)

        // Detached, locked without reason, prunable with reason
        #expect(parsed[2].branch == nil)
        #expect(parsed[2].isDetached == true)
        #expect(parsed[2].isLocked == true)
        #expect(parsed[2].lockReason == nil)
        #expect(parsed[2].isPrunable == true)
        #expect(parsed[2].prunableReason == "gitdir file points to non-existent location")
        #expect(parsed[2].existsOnDisk == false)

        // Bare with zero HEAD and prunable without reason
        #expect(parsed[3].isBare == true)
        #expect(parsed[3].headHash == "")
        #expect(parsed[3].isPrunable == true)
        #expect(parsed[3].prunableReason == nil)
    }

    @Test func derivesSanitizedSuggestedWorktreePaths() {
        #expect(WorktreePathHelper.sanitizedBranchSlug("feat/worktree-ui") == "feat-worktree-ui")
        #expect(WorktreePathHelper.sanitizedBranchSlug("  fix: a / b * c  ") == "fix-a-b-c")
        #expect(WorktreePathHelper.sanitizedBranchSlug("///...") == "")

        let suggested = WorktreePathHelper.suggestedPath(
            mainRepoPath: "/Users/dev/Code/GitX",
            branchOrLabel: "feat/worktree-ui"
        )
        #expect(suggested == "/Users/dev/Code/GitX-feat-worktree-ui")

        let fallback = WorktreePathHelper.suggestedPath(
            mainRepoPath: "/Users/dev/Code/GitX",
            branchOrLabel: "///"
        )
        #expect(fallback == "/Users/dev/Code/GitX-worktree")
    }

    @Test func classifiesGitCommonDirEventsForLinkedWorktrees() {
        let commonDir = "/tmp/main-repo/.git"
        let wtGitDir = "/tmp/main-repo/.git/worktrees/feat-wt"

        #expect(DirectoryWatcher.classify(
            paths: ["\(commonDir)/refs/heads/main"],
            gitDirPath: wtGitDir,
            gitCommonDirPath: commonDir
        ) == .gitMetadata)

        #expect(DirectoryWatcher.classify(
            paths: ["\(commonDir)/packed-refs"],
            gitDirPath: wtGitDir,
            gitCommonDirPath: commonDir
        ) == .gitMetadata)

        #expect(DirectoryWatcher.classify(
            paths: ["\(wtGitDir)/locked"],
            gitDirPath: wtGitDir,
            gitCommonDirPath: commonDir
        ) == .gitMetadata)

        #expect(DirectoryWatcher.classify(
            paths: ["\(commonDir)/worktrees/feat-wt/HEAD"],
            gitDirPath: wtGitDir,
            gitCommonDirPath: commonDir
        ) == .gitMetadata)

        #expect(DirectoryWatcher.classify(
            paths: ["\(commonDir)/objects/ab/123456", "\(wtGitDir)/index.lock"],
            gitDirPath: wtGitDir,
            gitCommonDirPath: commonDir
        ).isEmpty)
    }
}

@MainActor
struct AppStoreWorktreeHierarchyTests {
    @Test func decodesLegacySavedRepositoryWithoutParentRepositoryId() throws {
        let legacyJSON = """
        {
            "id": "11111111-1111-1111-1111-111111111111",
            "name": "GitX",
            "path": "/tmp/GitX",
            "accentIndex": 2,
            "addedAt": "2026-01-01T00:00:00Z",
            "isPinned": true
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let repo = try decoder.decode(SavedRepository.self, from: Data(legacyJSON.utf8))
        #expect(repo.name == "GitX")
        #expect(repo.isPinned == true)
        #expect(repo.parentRepositoryId == nil)
        #expect(repo.isLinkedWorktree == false)
    }

    @Test func managesSchemeAHierarchyStatsDeduplicationAndCascadeCleanup() async throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXWorktreeStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let persistence = RepoStorePersistence(baseDirectory: tempDir)
        let store = AppStore(persistence: persistence)

        let parent = SavedRepository(
            name: "MainRepo",
            path: tempDir.appendingPathComponent("MainRepo").path,
            iconFileName: "custom-parent.png"
        )
        store.repositories = [parent]
        store.statusSummaries[parent.id] = RepositoryStatusSummary(
            currentBranch: "main",
            unstagedCount: 1
        )

        let wt = GitWorktree(
            path: tempDir.appendingPathComponent("MainRepo-feat").path,
            headHash: "abcdef1234567890",
            branch: "feat/wt",
            isMain: false,
            isCurrent: false,
            isDetached: false,
            isBare: false,
            isLocked: false,
            lockReason: nil,
            isPrunable: false,
            prunableReason: nil
        )

        // Open linked worktree registers under parent (Scheme A)
        let sameWindowResult = await store.openWorktree(wt, from: parent, inNewWindow: false)
        #expect(sameWindowResult == nil)
        #expect(store.repositories.count == 2)
        #expect(store.topLevelRepositories.count == 1)
        let children = store.childWorktrees(for: parent.id)
        #expect(children.count == 1)
        let child = children[0]
        #expect(child.parentRepositoryId == parent.id)
        #expect(child.isLinkedWorktree == true)
        #expect(store.activeSession.selectedDestination == .repository(child.id))

        // Deduplicates repeat open; inNewWindow creates a secondary session
        let newSessionId = await store.openWorktree(wt, from: parent, inNewWindow: true)
        #expect(newSessionId != nil)
        #expect(store.repositories.count == 2)
        if let newSessionId {
            store.unregisterSecondarySession(newSessionId)
        }

        // Child inherits parent icon
        #expect(store.iconPath(for: child) == store.iconPath(for: parent))

        // Deduplicated counts & filteredRepositories exclude linked worktrees
        store.statusSummaries[child.id] = RepositoryStatusSummary(
            currentBranch: "feat/wt",
            unstagedCount: 3,
            aheadCount: 2
        )
        #expect(store.count(for: .all) == 1)
        #expect(store.dirtyCount == 1)
        #expect(store.unpushedCount == 0)
        #expect(store.filteredRepositories.map(\.id) == [parent.id])

        // updateWorktreePath keeps hierarchy intact
        let movedPath = tempDir.appendingPathComponent("MainRepo-feat-moved").path
        store.updateWorktreePath(from: wt.path, to: movedPath)
        #expect(WorktreePathHelper.canonicalPath(store.childWorktrees(for: parent.id)[0].path) == WorktreePathHelper.canonicalPath(movedPath))

        // removeLinkedWorktreeRecord cleans child and switches active tab back to parent
        store.removeLinkedWorktreeRecord(atPath: movedPath, fallbackMainPath: parent.path)
        #expect(store.repositories.count == 1)
        #expect(store.childWorktrees(for: parent.id).isEmpty)
        #expect(store.activeSession.selectedDestination == .repository(parent.id))

        // Cascade delete when removing parent repository
        _ = await store.openWorktree(wt, from: parent, inNewWindow: false)
        #expect(store.repositories.count == 2)
        store.removeRepository(parent.id)
        #expect(store.repositories.isEmpty)
        #expect(store.activeSession.openTabRepoIds.isEmpty)
        #expect(store.activeSession.selectedDestination == .dashboard)
    }
}

@MainActor
struct GitWorktreeIntegrationTests {
    @Test func endToEndWorktreeLifecycleWithRealGitRepo() async throws {
        let tempBase = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXWorktreeE2E-\(UUID().uuidString)", isDirectory: true)
        let mainURL = tempBase.appendingPathComponent("MainRepo", isDirectory: true)
        let featURL = tempBase.appendingPathComponent("MainRepo-feat-demo", isDirectory: true)
        let movedFeatURL = tempBase.appendingPathComponent("MainRepo-feat-moved", isDirectory: true)
        let detachedURL = tempBase.appendingPathComponent("MainRepo-detached", isDirectory: true)

        try FileManager.default.createDirectory(at: mainURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let mainPath = mainURL.path
        _ = try await GitRunner.shared.run(args: ["init", "-b", "main"], in: mainPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.name", "Tester"], in: mainPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.email", "tester@example.com"], in: mainPath)

        try "hello\n".write(to: mainURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "."], in: mainPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "initial"], in: mainPath)

        // Add new-branch worktree & detached worktree
        try await GitService.addWorktree(
            at: mainPath,
            destinationPath: featURL.path,
            mode: .newBranch(name: "feat/demo", startPoint: nil)
        )
        try await GitService.addWorktree(
            at: mainPath,
            destinationPath: detachedURL.path,
            mode: .detachedHead(startPoint: "HEAD")
        )

        var list = try await GitService.worktrees(at: mainPath)
        #expect(list.count == 3)
        #expect(list[0].isMain == true && list[0].isCurrent == true)
        #expect(list.contains { $0.branch == "feat/demo" && !$0.isMain })
        #expect(list.contains { $0.isDetached && !$0.isMain })

        // resolveGitCommonDirectory returns main .git for both main & linked worktree
        let mainCommon = GitService.resolveGitCommonDirectory(at: mainPath)
        let featCommon = GitService.resolveGitCommonDirectory(at: featURL.path)
        #expect(mainCommon != nil)
        #expect(mainCommon == featCommon)

        // Dirty file quick status
        try "dirty\n".write(to: featURL.appendingPathComponent("dirty.txt"), atomically: true, encoding: .utf8)
        let dirtyStatus = await GitService.worktreeQuickStatus(at: featURL.path)
        #expect(dirtyStatus?.dirtyCount == 1)

        // Lock with reason & unlock
        try await GitService.lockWorktree(at: mainPath, worktreePath: featURL.path, reason: "testing lock")
        list = try await GitService.worktrees(at: mainPath)
        let lockedEntry = try #require(list.first { $0.branch == "feat/demo" })
        #expect(lockedEntry.isLocked == true)
        #expect(lockedEntry.lockReason == "testing lock")

        try await GitService.unlockWorktree(at: mainPath, worktreePath: featURL.path)
        list = try await GitService.worktrees(at: mainPath)
        #expect(list.first { $0.branch == "feat/demo" }?.isLocked == false)

        // Move worktree
        try await GitService.moveWorktree(at: mainPath, fromPath: featURL.path, toPath: movedFeatURL.path)
        list = try await GitService.worktrees(at: mainPath)
        #expect(list.contains {
            WorktreePathHelper.canonicalPath($0.path) == WorktreePathHelper.canonicalPath(movedFeatURL.path)
        })

        // Manually remove detached worktree directory to trigger prunable -> prune
        try FileManager.default.removeItem(at: detachedURL)
        list = try await GitService.worktrees(at: mainPath)
        #expect(list.first { $0.isDetached }?.isPrunable == true)

        try await GitService.pruneWorktrees(at: mainPath)
        list = try await GitService.worktrees(at: mainPath)
        #expect(list.count == 2)

        // Force remove dirty moved worktree and delete its branch
        try await GitService.removeWorktree(at: mainPath, worktreePath: movedFeatURL.path, force: true)
        try await GitService.deleteBranch(at: mainPath, name: "feat/demo", force: true)

        list = try await GitService.worktrees(at: mainPath)
        #expect(list.count == 1)
        let branches = try await GitService.branches(at: mainPath)
        #expect(!branches.contains { $0.name == "feat/demo" })
    }
}

// MARK: - Conflict Resolver Tests

struct ConflictParserTests {
    @Test func parsesAndRendersStandardTwoWayConflictPreservingLineEndings() {
        let crlfInput = [
            "# Demo",
            "<<<<<<< HEAD",
            "line-ours",
            "=======",
            "line-theirs",
            ">>>>>>> feat/x",
            "middle",
            "<<<<<<< HEAD",
            "a1",
            "=======",
            "b1",
            ">>>>>>> feat/x",
            "footer"
        ].joined(separator: "\r\n") + "\r\n"

        var parsed = ConflictParser.parse(text: crlfInput, path: "README.md")
        #expect(parsed.lineEnding == "\r\n")
        #expect(parsed.hasTrailingNewline == true)
        #expect(parsed.totalConflictCount == 2)
        #expect(parsed.allResolved == false)
        #expect(ConflictParser.render(file: parsed) == nil)

        // Apply ours on block 1, custom edit on block 2
        for idx in parsed.segments.indices {
            if case var .conflict(block) = parsed.segments[idx] {
                block.choice = block.id == 1 ? .bothOursFirst : .custom("a1 + b1")
                parsed.segments[idx] = .conflict(block)
            }
        }
        #expect(parsed.allResolved == true)
        let rendered = ConflictParser.render(file: parsed)
        #expect(rendered == "# Demo\r\nline-ours\r\nline-theirs\r\nmiddle\r\na1 + b1\r\nfooter\r\n")
        #expect(ConflictParser.containsConflictMarkers(rendered ?? "") == false)
        #expect(ConflictParser.containsConflictMarkers(crlfInput) == true)
    }

    @Test func parsesDiff3ConflictAndDropsBaseOnRender() {
        let input = [
            "top",
            "<<<<<<< HEAD",
            "ours",
            "||||||| base",
            "common-base",
            "=======",
            "theirs",
            ">>>>>>> branch-b",
            "bottom"
        ].joined(separator: "\n")

        var parsed = ConflictParser.parse(text: input, path: "app.swift")
        #expect(parsed.hasTrailingNewline == false)
        #expect(parsed.totalConflictCount == 1)
        let block = parsed.blocks[0]
        #expect(block.baseLines == ["common-base"])
        #expect(block.oursLines == ["ours"])
        #expect(block.theirsLines == ["theirs"])

        for idx in parsed.segments.indices {
            if case var .conflict(b) = parsed.segments[idx] {
                b.choice = .theirs
                parsed.segments[idx] = .conflict(b)
            }
        }
        #expect(ConflictParser.render(file: parsed) == "top\ntheirs\nbottom")
    }

    @Test func handlesUnclosedMarkerAndPorcelainConflictCodes() {
        let unclosed = "before\n<<<<<<< HEAD\nline1\n"
        let parsed = ConflictParser.parse(text: unclosed, path: "broken.txt")
        #expect(parsed.totalConflictCount == 0)
        #expect(parsed.allResolved == true)
        #expect(ConflictParser.render(file: parsed) == unclosed)

        let rawStatus = [
            "# branch.head main",
            "u UU N... 100644 100644 100644 100644 a b c both.txt",
            "u DU N... 000000 100644 100644 100644 0 b c del_us.txt",
            "u UD N... 100644 000000 100644 100644 a 0 c del_them.txt"
        ].joined(separator: "\0") + "\0"
        let status = GitService.parsePorcelainV2Status(rawStatus)
        #expect(status.changes.count == 3)
        #expect(status.changes[0].conflictKind == .bothModified)
        #expect(status.changes[1].conflictKind == .deletedByUs)
        #expect(status.changes[1].conflictKind?.isDeleteModify == true)
        #expect(status.changes[2].conflictKind == .deletedByThem)
        #expect(status.changes[2].conflictKind?.hasTheirsVersion == false)
    }
}

@MainActor
struct GitConflictResolutionIntegrationTests {
    @Test func resolvesTextConflictContinuesAndAbortsMerge() async throws {
        let tempBase = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXConflictE2E-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBase, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let repoPath = tempBase.path
        _ = try await GitRunner.shared.run(args: ["init", "-b", "main"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.name", "Tester"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.email", "tester@example.com"], in: repoPath)

        let fileURL = tempBase.appendingPathComponent("README.md")
        try "# Demo\nbase\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "README.md"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "init"], in: repoPath)

        // Create branch feat-b with conflicting line
        _ = try await GitRunner.shared.run(args: ["checkout", "-b", "feat-b"], in: repoPath)
        try "# Demo\n222\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["commit", "-am", "feat-b edit"], in: repoPath)

        // Modify main with conflicting line
        _ = try await GitRunner.shared.run(args: ["checkout", "main"], in: repoPath)
        try "# Demo\n111\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["commit", "-am", "main edit"], in: repoPath)

        // Trigger merge conflict -> abort
        let firstMerge = try await GitRunner.shared.run(args: ["merge", "feat-b"], in: repoPath, allowFailure: true)
        #expect(!firstMerge.succeeded)
        let detected = GitService.operationInProgress(at: repoPath)
        #expect(detected?.kind == .merge)
        #expect(detected?.sourceLabel == "feat-b")

        try await GitService.abortOperation(at: repoPath, kind: .merge)
        #expect(GitService.operationInProgress(at: repoPath) == nil)
        let afterAbort = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(afterAbort == "# Demo\n111\n")

        // Trigger merge conflict again -> resolve with custom micro-edit -> save & stage -> continue
        let secondMerge = try await GitRunner.shared.run(args: ["merge", "feat-b"], in: repoPath, allowFailure: true)
        #expect(!secondMerge.succeeded)

        var parsed = ConflictParser.loadFromDisk(repoPath: repoPath, filePath: "README.md")
        #expect(parsed.totalConflictCount == 1)
        for idx in parsed.segments.indices {
            if case var .conflict(block) = parsed.segments[idx] {
                block.choice = .custom("111 + 222")
                parsed.segments[idx] = .conflict(block)
            }
        }
        let rendered = try #require(ConflictParser.render(file: parsed))
        try await GitService.saveResolvedFileAndStage(at: repoPath, filePath: "README.md", content: rendered)

        let working = try await GitService.workingChanges(at: repoPath)
        #expect(working.changes.allSatisfy { !$0.isConflicted })

        try await GitService.continueOperation(at: repoPath, kind: .merge)
        #expect(GitService.operationInProgress(at: repoPath) == nil)
        let finalContent = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(finalContent == "# Demo\n111 + 222\n")
    }

    @Test func resolvesDeleteModifyConflict() async throws {
        let tempBase = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("GitXConflictDU-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempBase, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let repoPath = tempBase.path
        _ = try await GitRunner.shared.run(args: ["init", "-b", "main"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.name", "Tester"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["config", "user.email", "tester@example.com"], in: repoPath)

        let fileURL = tempBase.appendingPathComponent("target.txt")
        try "v1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["add", "target.txt"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "init"], in: repoPath)

        // Branch modifies file
        _ = try await GitRunner.shared.run(args: ["checkout", "-b", "modify-branch"], in: repoPath)
        try "v2-modified\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = try await GitRunner.shared.run(args: ["commit", "-am", "modify target"], in: repoPath)

        // Main deletes file
        _ = try await GitRunner.shared.run(args: ["checkout", "main"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["rm", "target.txt"], in: repoPath)
        _ = try await GitRunner.shared.run(args: ["commit", "-m", "delete target"], in: repoPath)

        let mergeRes = try await GitRunner.shared.run(args: ["merge", "modify-branch"], in: repoPath, allowFailure: true)
        #expect(!mergeRes.succeeded)
        let working = try await GitService.workingChanges(at: repoPath)
        #expect(working.changes.first?.conflictKind == .deletedByUs)

        // Accept incoming modified version
        try await GitService.resolveConflictUsingTheirs(at: repoPath, filePath: "target.txt")
        try await GitService.continueOperation(at: repoPath, kind: .merge)
        #expect(GitService.operationInProgress(at: repoPath) == nil)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == "v2-modified\n")
    }
}
