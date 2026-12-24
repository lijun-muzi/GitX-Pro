import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GitX

@MainActor
struct InterfaceStyleTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func navigationLabelsStayLegibleOnNeutralSurfaces(scheme: ColorScheme) {
        let palette = GlassPalette(scheme: scheme)
        var environment = EnvironmentValues()
        environment.colorScheme = scheme

        func luminance(_ color: Color) -> Float {
            let rgb = color.resolve(in: environment)
            return 0.2126 * rgb.linearRed + 0.7152 * rgb.linearGreen + 0.0722 * rgb.linearBlue
        }

        func contrast(_ text: Color, on background: Color) -> Float {
            let a = luminance(text)
            let b = luminance(background)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }

        for background in [palette.canvas, palette.sidebar, palette.control, palette.selection, palette.grouped] {
            #expect(contrast(palette.secondary, on: background) >= 4.5)
        }
        #expect(contrast(palette.accent, on: palette.selection) >= 4.5)
    }

    @Test(arguments: [ColorScheme.light, .dark], [CGFloat.zero, 1])
    func glassEdgeFadesOnceIntoAClearInterior(scheme: ColorScheme, lift: CGFloat) throws {
        let edge = GlassEdge(shape: RoundedRectangle(cornerRadius: 12, style: .continuous), lift: lift)
            .frame(width: 120, height: 32)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: edge)
        renderer.scale = 3
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))

        // Sample from the lit right edge towards the label. A second bright
        // band inside the first one makes the selection look double outlined.
        let alpha = try (1...24).map { offset in
            let pixel = try #require(bitmap.colorAt(x: bitmap.pixelsWide - offset, y: bitmap.pixelsHigh / 2))
            return pixel.alphaComponent
        }
        let peak = try #require(alpha.max())
        #expect(peak > 0.02 && peak < 1)
        let start = try #require(alpha.firstIndex(of: peak))
        for (outer, inner) in zip(alpha[start...], alpha.dropFirst(start + 1)) {
            #expect(inner <= outer + 0.01)
        }
        #expect(alpha.suffix(6).allSatisfy { $0 == 0 })
    }

    @Test func glassLensKeepsItsCenterAndReturnsToTheOriginalBounds() {
        let item = CGRect(x: 164, y: 4, width: 100, height: 32)
        #expect(NavigationLens.expanded(item, lift: 0) == item)
        #expect(NavigationLens.expanded(item, lift: -0.1) == item)
        let moving = NavigationLens.expanded(item, lift: 1)
        #expect(moving.midX == item.midX)
        #expect(moving.midY == item.midY)
        #expect(abs(moving.width - 112) < 0.001)
        #expect(abs(moving.height - 43.2) < 0.001)
    }

    @Test func refractionTapersFromRimWithoutBendingTheCenterAtRest() {
        let h: CGFloat = 32
        #expect(NavigationLens.sampleInset(depth: 0, height: h, strength: 0) == 0)
        let band = NavigationLens.bandWidth(height: h, strength: 1)
        let samples = (0...24).map {
            NavigationLens.sampleInset(depth: CGFloat($0) / 24 * band, height: h, strength: 1)
        }
        #expect(samples[0] > 0)
        #expect(samples.last == 0)
        for (outer, inner) in zip(samples, samples.dropFirst()) {
            #expect(outer >= inner && inner >= 0)
        }
    }

    @Test func scrubbingUsesRealItemEdgesAndCancelsOutsideTheTrack() {
        let frames = [
            "long": CGRect(x: 0, y: 0, width: 180, height: 28),
            "short": CGRect(x: 184, y: 0, width: 48, height: 28)
        ]
        func target(_ x: CGFloat, _ y: CGFloat = 14) -> String? {
            NavigationLens.target(at: CGPoint(x: x, y: y), in: frames)
        }
        #expect(target(177) == "long")
        #expect(target(181) == "long")
        #expect(target(183) == "short")
        #expect(target(212) == "short")
        #expect(target(-1) == nil)
        #expect(target(236) == nil)
        #expect(target(80, 40) == nil)
    }

    @Test func transparencyMigratesWithoutResettingOtherPreferences() throws {
        for (input, expected) in [("", 40), (",\"glassTransparency\":\"invalid\"", 40),
                                  (",\"glassTransparency\":-20", 0), (",\"glassTransparency\":105", 75),
                                  (",\"glassTransparency\":63", 65)] {
            let data = Data("""
            {"interfaceStyle":"glass","themeMode":"dark","language":"en","autoRefreshEnabled":false\(input)}
            """.utf8)
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            #expect(settings.glassTransparency == expected)
            #expect(settings.interfaceStyle == .glass)
            #expect(settings.themeMode == .dark)
            #expect(settings.language == .en)
            #expect(!settings.autoRefreshEnabled)
        }
    }

    @Test func missingOrUnknownBackgroundKeepsTheDefaultAndOtherPreferences() throws {
        #expect(AppSettings().backgroundStyle == .standard)
        for field in ["", ",\"backgroundStyle\":\"unknown\""] {
            let data = Data("""
            {"interfaceStyle":"glass","themeMode":"dark","glassTransparency":65\(field)}
            """.utf8)
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            #expect(settings.backgroundStyle == .standard)
            #expect(settings.interfaceStyle == .glass)
            #expect(settings.themeMode == .dark)
            #expect(settings.glassTransparency == 65)
        }
    }

    @Test func backgroundChoicePersistsIndependentlyOfAppearanceAndTransparency() async throws {
        try await withDemo { persistence, _, _ in
            let store = AppStore(persistence: persistence)
            store.setGlassTransparency(65)
            store.setBackgroundStyle(.softGradient)
            store.setThemeMode(.dark)
            store.setInterfaceStyle(.classic)
            let restored = AppStore(persistence: persistence)
            #expect(restored.settings.backgroundStyle == .softGradient)
            restored.setBackgroundStyle(.standard)
            let settings = persistence.loadSettings()
            #expect(settings.backgroundStyle == .standard)
            #expect(settings.themeMode == .dark)
            #expect(settings.interfaceStyle == .classic)
            #expect(settings.glassTransparency == 65)
        }
    }

    @Test func glassTransparencyPreviewsAcrossWindowsAndSavesOnRelease() async throws {
        try await withDemo { persistence, alpha, _ in
            let store = AppStore(persistence: persistence)
            store.settings.autoCheckUpdates = false
            store.settings.autoRefreshEnabled = false
            store.repositories = [alpha]
            store.openRepository(alpha.id)
            let otherID = store.openNewWindow(with: alpha.id)
            let other = try #require(store.session(for: otherID))
            let workspace = store.workspaceModel(for: alpha)
            workspace.commitSummary = "Demo draft"
            store.setGlassTransparency(20)
            for value in [25, 40, 55, 75] {
                store.setGlassTransparency(value, preview: true)
                #expect(store.glassTransparency == value)
                #expect(persistence.loadSettings().glassTransparency == 20)
            }
            store.finishGlassTransparencyPreview()
            #expect(persistence.loadSettings().glassTransparency == 75)
            store.setInterfaceStyle(.classic)
            store.setThemeMode(.dark)
            store.setInterfaceStyle(.glass)
            #expect(AppStore(persistence: persistence).glassTransparency == 75)
            #expect(store.primarySession.openTabRepoIds == [alpha.id])
            #expect(other.selectedDestination == .repository(alpha.id))
            #expect(store.workspaceModel(for: alpha) === workspace)
            #expect(workspace.commitSummary == "Demo draft")
            store.setGlassTransparency(0)
            #expect(persistence.loadSettings().glassTransparency == 0)
            store.setGlassTransparency(GlassTransparency.standard)
            #expect(persistence.loadSettings().glassTransparency == 40)
        }
    }

    @Test func classicAndReduceTransparencyAlwaysUseSolidSurfaces() {
        for value in [0, 20, 40, 65, 75] {
            #expect(GlassTransparency.fraction(value, style: .glass, reduceTransparency: false) == Double(value) / 100)
            #expect(GlassTransparency.fraction(value, style: .classic, reduceTransparency: false) == 0)
            #expect(GlassTransparency.fraction(value, style: .glass, reduceTransparency: true) == 0)
        }
    }

    @Test func switchingStyleDuringPreviewKeepsTheLastVisibleValue() async throws {
        try await withDemo { persistence, _, _ in
            let store = AppStore(persistence: persistence)
            store.setGlassTransparency(65, preview: true)
            store.setInterfaceStyle(.classic)
            let restarted = AppStore(persistence: persistence)
            #expect(restarted.settings.interfaceStyle == .classic)
            #expect(restarted.glassTransparency == 65)
            restarted.setInterfaceStyle(.glass)
            #expect(restarted.glassTransparency == 65)
        }
    }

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

    @Test(arguments: [NavigationDestination.dashboard, .globalStats])
    func globalPageKeepsRepositoryTabsClickable(destination: NavigationDestination) async throws {
        try await withDemo { persistence, alpha, beta in
            // Host a secondary session offscreen, without starting the main window's Git tasks.
            let store = AppStore(persistence: persistence)
            store.settings.autoRefreshEnabled = false
            store.settings.autoCheckUpdates = false
            store.repositories = [alpha, beta]
            store.globalStats = .empty
            let session = WindowSession(
                isPrimary: false, selectedDestination: destination,
                openTabRepoIds: [alpha.id, beta.id], isSidebarVisible: false
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1020, height: 680),
                styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false
            )
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            defer { window.close() }
            let host = NSHostingView(rootView: MainView(session: session)
                .environment(store).environment(session).interfaceStyle(.glass))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()

            let views = descendants(host)
            let page = try #require(views.compactMap { $0 as? NSScrollView }.max { $0.bounds.height < $1.bounds.height })
            let frame = try #require(host.superview)
            for repo in [alpha, beta] {
                let tab = try #require(views.first { $0.identifier?.rawValue == "repository-tab-\(repo.id)" })
                let rect = tab.convert(tab.bounds, to: nil)
                #expect(page.convert(page.bounds, to: nil).maxY <= rect.minY)
                let center = NSPoint(x: rect.midX, y: rect.midY)
                #expect(frame.hitTest(frame.convert(center, from: nil)) === tab)
            }
        }
    }

    @Test(arguments: [0, GlassTransparency.standard, 75])
    func switchingGlassHighlightsKeepsTheTabTargetsInPlace(transparency: Int) async throws {
        try await withDemo { persistence, alpha, beta in
            let store = AppStore(persistence: persistence)
            store.settings.autoRefreshEnabled = false
            store.settings.autoCheckUpdates = false
            store.repositories = [alpha, beta]
            let session = WindowSession(
                isPrimary: false, selectedDestination: .repository(alpha.id),
                openTabRepoIds: [alpha.id, beta.id]
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 52),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: ActiveRepoTabBar(titlebarHeight: 52)
                .environment(store).environment(session).interfaceStyle(.glass, transparency: transparency))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let frame = try #require(host.superview)
            let tabs = try [alpha, beta].map { repo in
                try #require(descendants(host).first { $0.identifier?.rawValue == "repository-tab-\(repo.id)" })
            }
            let centers = tabs.map { tab in
                tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: frame)
            }
            for repo in [beta, alpha, beta] {
                session.selectedDestination = .repository(repo.id)
                host.layoutSubtreeIfNeeded()
                for (tab, center) in zip(tabs, centers) {
                    #expect(frame.hitTest(center) === tab)
                }
            }
        }
    }

    @Test(arguments: [InterfaceStyle.classic, .glass])
    func mouseWheelScrollsOnlyTheOverflowingTabStrip(style: InterfaceStyle) async throws {
        try await withDemo { persistence, alpha, beta in
            let store = AppStore(persistence: persistence)
            store.settings.autoRefreshEnabled = false
            store.settings.autoCheckUpdates = false
            store.repositories = [alpha, beta]
            let session = WindowSession(
                isPrimary: false, selectedDestination: .repository(alpha.id),
                openTabRepoIds: [alpha.id, beta.id]
            )
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: ActiveRepoTabBar(titlebarHeight: 52)
                .environment(store).environment(session).interfaceStyle(style))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()

            let tab = try #require(descendants(host).first { $0.identifier?.rawValue == "repository-tab-\(alpha.id)" })
            let clip = try #require(tab.enclosingScrollView?.contentView)
            let limit = clip.documentRect.maxX - clip.bounds.width
            try #require(limit > 0)
            let center = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
            @MainActor func wheel(_ delta: CGFloat, at point: NSPoint, precise: Bool = false) {
                let event = TabWheelEvent()
                event.target = window
                event.point = point
                event.delta = delta
                event.precise = precise
                NSApplication.shared.sendEvent(event)
            }
            wheel(-1, at: .zero)
            #expect(clip.bounds.minX == 0)
            wheel(-1, at: center)
            #expect(clip.bounds.minX > 0)
            let firstStep = clip.bounds.minX
            wheel(-5, at: center, precise: true)
            #expect(clip.bounds.minX == firstStep + 5)
            wheel(-100, at: center)
            #expect(clip.bounds.minX == limit)
            wheel(100, at: center)
            #expect(clip.bounds.minX == 0)

            window.setContentSize(NSSize(width: 800, height: 100))
            host.layoutSubtreeIfNeeded()
            #expect(clip.documentRect.width <= clip.bounds.width)
            wheel(-1, at: center)
            #expect(clip.bounds.minX == 0)
            #expect(session.selectedDestination == .repository(alpha.id))
        }
    }

    @Test(arguments: [InterfaceStyle.classic, .glass])
    func diffDisclosureKeepsSelectionAndExpandsEachGapIndependently(style: InterfaceStyle) async throws {
        try await withDemo { _, demo, _ in
            let path = "sample.txt"
            let original = (1...330).map { "line \($0)" }.joined(separator: "\n")
            try original.write(to: URL(fileURLWithPath: demo.path).appendingPathComponent(path), atomically: true, encoding: .utf8)
            let patch = """
            diff --git a/sample.txt b/sample.txt
            --- a/sample.txt
            +++ b/sample.txt
            @@ -1 +1 @@
            -line 1
            +first
            @@ -75 +75 @@
            -line 75
            +second
            """
            var file = try #require(DiffParser.parse(diffText: patch).first)
            file.contextGaps = DiffPreview.contextGaps(for: file, original: original)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 360),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: DiffView(files: [file]).interfaceStyle(style))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let table = try #require(descendants(host).compactMap { $0 as? NSTableView }.first)
            @MainActor func click(row: Int, show count: Int) throws {
                table.scrollRowToVisible(row)
                host.layoutSubtreeIfNeeded()
                let view = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true))
                let button = try #require(descendants(view).compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.tag == count })
                button.performClick(nil)
                host.layoutSubtreeIfNeeded()
            }
            try #require(table.numberOfRows == 8)
            table.selectRowIndexes(IndexSet(integer: 6), byExtendingSelection: false)
            try click(row: 3, show: 73)
            #expect(table.selectedRow == 79)
            try click(row: 80, show: 50)
            #expect(table.numberOfRows == 131)
            try click(row: 3, show: 0)
            #expect(table.selectedRow == 6)
            #expect(table.numberOfRows == 58)
            try click(row: 7, show: 255)
            #expect(table.numberOfRows == 263)
            try click(row: 7, show: 0)
            #expect(table.numberOfRows == 8)
        }
    }

    // NSEvent(cgEvent:) has no target window for an offscreen view.
    private final class TabWheelEvent: NSEvent, @unchecked Sendable {
        weak var target: NSWindow?
        var point = NSPoint.zero
        var delta: CGFloat = 0
        var precise = false
        override var type: NSEvent.EventType { .scrollWheel }
        override var window: NSWindow? { target }
        override var locationInWindow: NSPoint { point }
        override var scrollingDeltaY: CGFloat { delta }
        override var scrollingDeltaX: CGFloat { 0 }
        override var hasPreciseScrollingDeltas: Bool { precise }
        override var phase: NSEvent.Phase { [] }
        override var momentumPhase: NSEvent.Phase { [] }
        override var modifierFlags: NSEvent.ModifierFlags { [] }
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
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
