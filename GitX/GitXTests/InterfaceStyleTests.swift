import AppKit
import Foundation
import Metal
import ScreenCaptureKit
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

    @Test func workspaceStackReusesOnlyRecentlyVisitedOpenTabs() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        let open = [a, b, c, d, e] + (0..<100).map { _ in UUID() }
        let first = WorkspaceStack.mountedIDs(a, recent: [], open: open)
        #expect(first == [a])
        let second = WorkspaceStack.mountedIDs(b, recent: first, open: open)
        #expect(second == [b, a])
        let back = WorkspaceStack.mountedIDs(a, recent: second, open: open)
        #expect(back == [a, b])
        let third = WorkspaceStack.mountedIDs(c, recent: back, open: open)
        #expect(third == [c, a, b])
        #expect(WorkspaceStack.mountedIDs(c, recent: third, open: [b, c]) == [c, b])
        let fourth = WorkspaceStack.mountedIDs(d, recent: third, open: open)
        let revisited = WorkspaceStack.mountedIDs(b, recent: fourth, open: open)
        #expect(revisited == [b, d, c, a])
        #expect(WorkspaceStack.mountedIDs(e, recent: revisited, open: open) == [e, b, d, c])
    }

    private struct InputProbe: NSViewRepresentable {
        func makeNSView(context: Context) -> NSTextField { NSTextField() }
        func updateNSView(_ view: NSTextField, context: Context) {
            view.isEnabled = context.environment.isEnabled
        }
    }

    @Test func parkedWorkspaceDisablesInputWithoutRestylingTheEntireTable() throws {
        func page(_ active: Bool) -> some View {
            HStack {
                InputProbe().workspaceInput()
                InputProbe()
            }
            .environment(\.workspaceIsActive, active)
        }
        let host = NSHostingView(rootView: page(true))
        host.frame.size = CGSize(width: 250, height: 40)
        for active in [true, false, true] {
            host.rootView = page(active)
            host.layoutSubtreeIfNeeded()
            let fields = descendants(host).compactMap { $0 as? NSTextField }
            #expect(fields.filter(\.isEnabled).count == (active ? 2 : 1))
        }
    }

    @Test(arguments: [60.0, 120.0])
    func longTabJumpLandsOnceAndFollowsChangingBadgeWidths(hz: Double) {
        let origin = CGRect(x: 0, y: 0, width: 172, height: 31)
        var target = CGRect(x: 720, y: 0, width: 78, height: 31)
        var lens = LensMotion(rect: origin)
        var previous = lens.rect.midX
        var peak = lens.lift
        var crossing: Int?
        var settled = false
        for tick in 0..<Int(hz) {
            if tick == Int(hz / 12) { target.size.width += 18 }
            let moving = lens.step(to: target, held: false, scrubbing: false, dt: 1 / hz,
                                   travel: LensMotion.tabTravel)
            #expect(abs(lens.rect.midX - previous) < 6500 / hz)
            previous = lens.rect.midX
            peak = max(peak, lens.lift)
            if crossing == nil && lens.rect.midX >= target.midX { crossing = tick }
            if let crossing {
                #expect(lens.rect.midX < target.midX + 10)
                // By this point the initial lift has decayed. Overshooting a
                // narrow target must not trigger another bulge on the way back.
                if Double(tick - crossing) / hz >= 0.12 { #expect(lens.lift < 0.35) }
            }
            if !moving { settled = true; break }
        }
        #expect(peak > 0.8 && crossing != nil && settled)
        #expect(lens.bounds == target)
        #expect(lens.opticalStrength == 0)
    }

    @Test(arguments: [60.0, 120.0])
    func quickClickLiftsWhileTravellingAndSpringsBackWithoutAPress(hz: Double) {
        let origin = CGRect(x: 0, y: 0, width: 145, height: 31)
        let target = CGRect(x: 149, y: 0, width: 83, height: 31)
        var lens = LensMotion(rect: origin)
        var maxLift: CGFloat = 0
        var rightmost = origin.midX
        var settled = false
        for _ in 0..<Int(hz) {
            let moving = lens.step(to: target, held: false, scrubbing: false, dt: 1 / hz)
            maxLift = max(maxLift, lens.lift)
            rightmost = max(rightmost, lens.rect.midX)
            #expect(lens.bounds.height < 40)
            #expect(lens.bounds.width > 0)
            if !moving {
                settled = true
                break
            }
        }
        #expect(maxLift > 0.65)
        #expect(rightmost > target.midX)
        #expect(rightmost < target.midX + 6)
        #expect(settled)
        #expect(lens.bounds == target)
        #expect(lens.lift == 0)
    }

    @Test func lensCanReverseBeforeLandingAndScrubWithoutMovingTheButtons() {
        let origin = CGRect(x: 0, y: 0, width: 102, height: 30)
        let target = origin.offsetBy(dx: 202, dy: 0)
        var lens = LensMotion(rect: origin)
        for _ in 0..<4 {
            let moving = lens.step(to: target, held: true, scrubbing: false, dt: 1.0 / 60)
            #expect(moving)
        }
        let inFlight = lens.rect.midX
        #expect(inFlight > origin.midX && inFlight < target.midX)
        let reversing = lens.step(to: origin, held: false, scrubbing: false, dt: 1.0 / 120)
        #expect(reversing)
        #expect(abs(lens.rect.midX - inFlight) < 25)
        let pointer = origin.offsetBy(dx: 44, dy: 0)
        _ = lens.step(to: pointer, held: true, scrubbing: true, dt: 1.0 / 60)
        #expect(lens.rect == pointer)
        for _ in 0..<60 {
            if !lens.step(to: origin, held: false, scrubbing: false, dt: 1.0 / 60) { break }
        }
        #expect(lens.bounds == origin)
    }

    @Test func refractionMatchesTheOutsideAtTheRimAndStaysSharpAtRest() {
        let h: CGFloat = 32
        let band = NavigationLens.bandWidth(height: h, strength: 1)
        for width: CGFloat in [26, 100, 420] {
            #expect(NavigationLens.magnification(depth: band, width: width, height: h, strength: 0) == 1)
            let samples = (0...24).map {
                NavigationLens.magnification(depth: CGFloat($0) / 24 * band, width: width, height: h, strength: 1)
            }
            #expect(samples[0] == 1)
            #expect(samples[24] > 1)
            #expect((samples[24] - 1) * width <= 9.001)
            for (outer, inner) in zip(samples, samples.dropFirst()) {
                #expect(outer <= inner && inner <= 1.12)
            }
        }
    }

    @Test func lensBendsBothEndsInwardWithoutBreakingStrokes() throws {
        let frame = CGRect(x: 0, y: 0, width: 90, height: 36)
        let lens = NavigationLens(frame: frame, strength: 1, baseHeight: 30)
        let band = NavigationLens.bandWidth(height: 30, strength: 1)
        let left = try #require(lens.ray(at: CGPoint(x: band / 2, y: 18)))
        let right = try #require(lens.ray(at: CGPoint(x: 90 - band / 2, y: 18)))
        #expect(left.point.x > band / 2)
        #expect(abs(left.point.x + right.point.x - 90) < 0.001)
        #expect(left.spread.dx < -0.5 && right.spread.dx > 0.5)
        #expect(lens.ray(at: CGPoint(x: 0, y: 18)) == nil)
        #expect(lens.ray(at: CGPoint(x: 45, y: 2))?.spread == .zero)

        // Refraction extends just past the zoom transition, not into the label centre.
        let inner = try #require(lens.ray(at: CGPoint(x: band, y: 18)))
        #expect(inner.spread.dx < -0.1)
        #expect(lens.ray(at: CGPoint(x: band * 1.25, y: 18))?.spread == .zero)

        // Each colour must sample the original strokes in order across the bevel.
        var last = [CGFloat](repeating: 0, count: 3)
        for i in 1...100 {
            let ray = try #require(lens.ray(at: CGPoint(x: CGFloat(i) / 10, y: 18)))
            let current = [ray.point.x - ray.spread.dx, ray.point.x, ray.point.x + ray.spread.dx]
            #expect(zip(last, current).allSatisfy { $0 < $1 })
            last = current
        }
    }

    @Test(arguments: [ColorScheme.light, .dark], [CGFloat(1), 2])
    func lensSplitsInkOnlyAtMovingEnds(scheme: ColorScheme, scale: CGFloat) throws {
        let size = CGSize(width: 100, height: 32)
        let strokes = Path { path in
            for x in [3, 14, 49, 84, 95] {
                path.addRect(CGRect(x: x, y: 8, width: 2, height: 16))
            }
        }.fill(scheme == .dark ? Color.white : Color.black)
        let source = try #require(LensBitmap(strokes, size: size, scale: scale, scheme: scheme))
        for strength: CGFloat in [0, 1] {
            let lens = NavigationLens(frame: CGRect(x: 8, y: 0, width: 84, height: 32),
                                      strength: strength, baseHeight: 30)
            let image = NSBitmapImageRep(cgImage: try #require(source.refracted(by: lens)))
            var split = Set<Int>()
            var ink = 0
            for x in 0..<image.pixelsWide {
                let pixel = try #require(image.colorAt(x: x, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                if pixel.alphaComponent > 0.5 { ink += 1 }
                if abs(pixel.redComponent - pixel.blueComponent) * pixel.alphaComponent > 0.15 {
                    split.insert(x / Int(scale))
                }
            }
            #expect(ink >= 8 * Int(scale))
            if strength == 0 {
                #expect(split.isEmpty)
            } else {
                #expect(split.contains(where: (8..<16).contains))
                #expect(split.contains(where: (84..<92).contains))
                #expect(split.allSatisfy { (8..<16).contains($0) || (84..<92).contains($0) })
            }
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
            {"themeMode":"dark","language":"en","autoRefreshEnabled":false\(input)}
            """.utf8)
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            #expect(settings.glassTransparency == expected)
            #expect(settings.themeMode == .dark)
            #expect(settings.language == .en)
            #expect(!settings.autoRefreshEnabled)
        }
    }

    @Test(arguments: [0, GlassTransparency.standard, GlassTransparency.maximum])
    func defaultLightCanvasStaysWhiteBehindGlass(transparency: Int) throws {
        let amount = GlassTransparency.fraction(transparency, reduceTransparency: false)
        let canvas = AppWindowBackground(style: .standard)
            .environment(\.colorScheme, .light)
            .environment(\.navigationTransparency, amount)
            .frame(width: 32, height: 64)
            .background(Color.black)
        let image = try #require(ImageRenderer(content: canvas).cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        for y in [0, bitmap.pixelsHigh / 2, bitmap.pixelsHigh - 1] {
            let pixel = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y)?.usingColorSpace(.sRGB))
            #expect(min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) > 0.999)
        }
    }

    @Test func missingOrUnknownBackgroundKeepsTheDefaultAndOtherPreferences() throws {
        #expect(AppSettings().backgroundStyle == .standard)
        for field in ["", ",\"backgroundStyle\":\"unknown\""] {
            let data = Data("""
            {"themeMode":"dark","glassTransparency":65\(field)}
            """.utf8)
            let settings = try JSONDecoder().decode(AppSettings.self, from: data)
            #expect(settings.backgroundStyle == .standard)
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
            let restored = AppStore(persistence: persistence)
            #expect(restored.settings.backgroundStyle == .softGradient)
            restored.setBackgroundStyle(.standard)
            let settings = persistence.loadSettings()
            #expect(settings.backgroundStyle == .standard)
            #expect(settings.themeMode == .dark)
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
            store.setThemeMode(.dark)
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

    @Test func reduceTransparencyAlwaysUsesSolidSurfaces() {
        for value in [0, 20, 40, 65, 75] {
            #expect(GlassTransparency.fraction(value, reduceTransparency: false) == Double(value) / 100)
            #expect(GlassTransparency.fraction(value, reduceTransparency: true) == 0)
        }
    }

    @Test func freshInstallKeepsDefaultTransparencyAndRestoresPinnedTabs() async throws {
        try await withDemo { persistence, repo, _ in
            let store = AppStore(persistence: persistence)
            #expect(store.glassTransparency == GlassTransparency.standard)
            store.settings.autoCheckUpdates = false
            store.settings.autoRefreshEnabled = false
            await store.bootstrap()
            store.repositories = [repo]
            store.openRepository(repo.id)
            store.togglePinTab(repo.id)
            let restored = AppStore(persistence: persistence)
            #expect(restored.glassTransparency == GlassTransparency.standard)
            #expect(restored.openTabRepoIds == [repo.id])
            #expect(restored.pinnedTabRepoIds == [repo.id])
        }
    }

    @Test(arguments: ["classic", "glass", "unknown"])
    func retiredStyleIsIgnoredAndDroppedOnSave(legacyStyle: String) async throws {
        try await withDemo { persistence, repo, _ in
            persistence.saveCatalog(PersistedRepoCatalog(groups: [], repositories: [repo]))
            let legacyJSON = """
            {
                "interfaceStyle": "\(legacyStyle)", "glassTransparency": 65, "backgroundStyle": "softGradient",
                "themeMode": "dark", "language": "en", "changesViewMode": "staging",
                "autoCheckUpdates": false, "autoRefreshEnabled": false, "useChangesTreeView": true
            }
            """
            let file = persistence.baseDirectory.appendingPathComponent("settings.json")
            try Data(legacyJSON.utf8).write(to: file)
            let store = AppStore(persistence: persistence)
            var expected = AppSettings(
                glassTransparency: 65, themeMode: .dark, backgroundStyle: .softGradient,
                autoRefreshEnabled: false, autoCheckUpdates: false,
                language: .en, changesViewMode: .staging, useChangesTreeView: true
            )
            #expect(store.settings == expected)
            #expect(store.repositories.map(\.id) == [repo.id])

            store.setGlassTransparency(55)
            expected.glassTransparency = 55
            #expect(persistence.loadSettings() == expected)
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
            let saved = try #require(json as? [String: Any])
            #expect(saved["interfaceStyle"] == nil)
        }
    }

    @Test(arguments: [false, true])
    func sidebarRefreshFeedbackOnlyTracksManualRequests(manual: Bool) async throws {
        try await withDemo { persistence, repo, _ in
            let store = AppStore(persistence: persistence)
            store.settings.autoRefreshEnabled = false
            store.settings.autoCheckUpdates = false
            store.repositories = [repo]

            // Observe even a very short scan without sleeping or polling the UI.
            await confirmation(expectedCount: manual ? 1 : 0) { changed in
                let initial = withObservationTracking {
                    store.isManuallyRefreshingStatuses
                } onChange: { changed() }
                #expect(!initial)
                await store.refreshAllStatuses(manual: manual)
            }
            #expect(!store.isManuallyRefreshingStatuses)
            #expect(store.statusSummaries[repo.id]?.isMissing == false)
        }
    }

    @Test(arguments: AppLanguage.allCases, [ColorScheme.light, .dark])
    func sidebarFooterFitsMinimumWidth(language: AppLanguage, scheme: ColorScheme) async throws {
        try await withDemo { persistence, _, _ in
            let store = AppStore(persistence: persistence)
            store.settings.autoCheckUpdates = false
            store.settings.autoRefreshEnabled = false
            let available = WorkspaceLayoutMetrics.sidebarMinUserWidth - 2 * SidebarView.panelInset
            for transparency in [0, GlassTransparency.standard, GlassTransparency.maximum] {
                let host = NSHostingView(rootView: SidebarFooter()
                    .environment(store)
                    .environment(\.appLanguage, language)
                    .environment(\.colorScheme, scheme)
                    .glassInterface(transparency: transparency)
                    .fixedSize())
                let size = host.fittingSize
                #expect(size.width > 0 && size.width <= available)
                #expect(size.height >= 32)
            }
        }
    }

    // ImageRenderer and cacheDisplay omit the native Liquid Glass layer. Capture
    // only this process's demo window so the test sees the composited labels.
    @available(macOS 26.0, *)
    @Test(arguments: [ColorScheme.light, .dark])
    func sidebarActionLabelsStayVisibleThroughGlass(scheme: ColorScheme) async throws {
        try await withDemo { persistence, _, _ in
            let store = AppStore(persistence: persistence)
            store.settings.autoRefreshEnabled = false
            store.settings.autoCheckUpdates = false
            let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 260, height: 64),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            defer { window.close() }
            let host = NSHostingView(rootView: SidebarFooter()
                .background { NavigationGlass(shape: RoundedRectangle(cornerRadius: 18), role: .sidebar) }
                .padding(7)
                .glassInterface()
                .background(GlassPalette(scheme: scheme).canvas)
                .environment(store)
                .environment(\.appLanguage, .zhHans)
                .environment(\.colorScheme, scheme))
            host.sizingOptions = []
            window.contentView = host
            window.orderBack(nil)
            window.display()

            let own = try await SCShareableContent.currentProcess
            let target = try #require(own.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
            let config = SCStreamConfiguration()
            config.width = 520
            config.height = 128
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config)
            let bitmap = NSBitmapImageRep(cgImage: image)

            // Sample inside each button, excluding the rim and its shadow.
            func visibleInk(_ columns: Range<Int>) -> Int {
                var count = 0
                for x in columns {
                    for y in 48..<80 {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        if scheme == .dark ? color.greenComponent > 0.55 : color.greenComponent < 0.55 {
                            count += 1
                        }
                    }
                }
                return count
            }
            #expect(visibleInk(46..<70) > 15, "Plus icon")
            #expect(visibleInk(76..<130) > 50, "Add label")
            #expect(visibleInk(442..<474) > 25, "Refresh icon")
        }
    }

    @Test func existingCatalogWithoutSettingsUsesTheSameDefaults() async throws {
        try await withDemo { persistence, repo, _ in
            persistence.saveCatalog(PersistedRepoCatalog(groups: [], repositories: [repo]))
            let store = AppStore(persistence: persistence)
            #expect(store.settings == AppSettings())
            #expect(store.repositories.map(\.id) == [repo.id])
        }
    }

    @Test
    func themeSweepGathersBeforeTheBandEntersFromTheTop() {
        let start = ThemeBandFrame(elapsed: 0)
        #expect(start.front < 0)
        #expect(start.gather == 0 && start.strength == 0)
        let middle = ThemeBandFrame(elapsed: 0.310)
        #expect(abs(middle.gather - 0.25) < 0.001)
        #expect(abs(middle.progress - 0.04) < 0.001)
        let release = ThemeBandFrame(elapsed: 0.620)
        #expect(release.front < 0)
        #expect(release.strength == 1 && release.gather == 1)
        #expect(release.rippleStrength == 0)
        let rebound = ThemeBandFrame(elapsed: 0.760)
        #expect(rebound.front > 0)
        #expect(rebound.rippleStrength > 0.7)
        // 140 ms into the 220 ms quadratic release, 80 ms remain.
        #expect(abs(rebound.gather - (80.0 / 220) * (80.0 / 220)) < 0.001)
    }

    @Test
    func themeSweepRevealsThePageBeforeTheAfterglowEnds() {
        let halfway = ThemeBandFrame(elapsed: 1.070)
        #expect(abs(halfway.front - 0.5) < 0.02)
        #expect(halfway.gather == 0)
        let bottom = ThemeBandFrame(elapsed: 1.620)
        #expect(abs(bottom.front - 1) < 0.03)
        #expect(bottom.rippleStrength == 0)
        let tail = ThemeBandFrame(elapsed: 2.020)
        #expect(tail.front > 1 + 0.12 + 0.6 / sqrt(28))
        #expect(tail.strength > 0)
        let end = ThemeBandFrame(elapsed: 3.320)
        #expect(end.strength < 0.0001 && end.progress == 1)
        let frames = (0...400).map { ThemeBandFrame(elapsed: Double($0) / 120) }
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.front <= $1.front })
    }

    @Test
    func themeSweepChangesPickerMaterialWhenTheCrestArrives() {
        let size = CGSize(width: 1200, height: 800)
        let picker = CGRect(x: 112, y: 752, width: 90, height: 32)
        let click = CGPoint(x: picker.midX, y: picker.midY)
        let offset = CGPoint(x: size.width, y: size.height / 2)
        #expect(!ThemeBandFrame(elapsed: 0.620).hasReached(picker, from: click, in: size))
        let arrival = ThemeBandFrame(elapsed: 1.620)
        #expect(arrival.hasReached(picker, from: click, in: size))
        #expect(!arrival.hasReached(picker, from: offset, in: size))
        #expect(ThemeBandFrame(elapsed: 2.020).hasReached(picker, from: offset, in: size))
    }

    @Test
    func themeSweepCompilesOnMetalDevices() {
        if MTLCreateSystemDefaultDevice() != nil {
            #expect(ThemeBandRenderer.shared != nil)
        }
    }

    @Test
    func themeSweepPreservesSnapshotChannels() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let renderer = try #require(ThemeBandRenderer.shared)
        let image = try #require(renderer.makeSnapshot(size: CGSize(width: 8, height: 8), scale: 1.25))
        image.setColor(NSColor(deviceRed: 0.1, green: 0.8, blue: 0.4, alpha: 1), atX: 0, y: 0)
        let texture = try #require(renderer.texture(from: image))
        #expect(texture.pixelFormat == .rgba8Unorm)
        let bytes = try #require(image.bitmapData)
        #expect(bytes[0] < bytes[2] && bytes[2] < bytes[1] && bytes[3] == 255)
    }

    @Test(arguments: AppThemeMode.allCases)
    func transparencyAndThemePersistIndependently(theme: AppThemeMode) async throws {
        try await withDemo { persistence, _, _ in
            let store = AppStore(persistence: persistence)
            for transparency in [0, 75] {
                store.setThemeMode(theme)
                #expect(store.displayedThemeMode == theme)
                store.setGlassTransparency(transparency)
                var expected = AppSettings(glassTransparency: transparency, themeMode: theme)
                #expect(store.settings == expected)
                #expect(persistence.loadSettings() == expected)

                expected.themeMode = theme == .dark ? .light : .dark
                store.setThemeMode(expected.themeMode)
                #expect(store.displayedThemeMode == expected.themeMode)
                #expect(store.settings == expected)
                #expect(persistence.loadSettings() == expected)
            }
        }
    }

    @Test func windowsShareBackgroundWithoutLosingSessionOrWorkspaceState() async throws {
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

            let switches = [(secondary, primary, AppBackgroundStyle.softGradient), (primary, secondary, AppBackgroundStyle.standard)]
            for (source, other, background) in switches {
                store.activeWindowId = source.id
                store.showRepoRefDrawer = !source.isSidebarVisible
                let drawerVisible = store.showRepoRefDrawer
                store.setBackgroundStyle(background)
                #expect(store.windowSessions.count == 2)
                #expect(store.activeWindowId == source.id)
                #expect(store.activeSession === source)
                #expect(store.settings.backgroundStyle == background)
                store.activeWindowId = other.id
                #expect(store.activeSession === other)
                #expect(store.settings.backgroundStyle == background)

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
                .environment(store).environment(session).glassInterface())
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

    // Supply the release in the same call stack, without pumping the application's
    // event queue. A deferred tab selection would still be stale after mouseDown.
    private final class TabTrackingWindow: NSWindow {
        var release: NSEvent?

        override func trackEvents(
            matching mask: NSEvent.EventTypeMask, timeout: TimeInterval, mode: RunLoop.Mode,
            handler trackingHandler: (NSEvent?, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {
            var stop = ObjCBool(false)
            trackingHandler(release, &stop)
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
            let window = TabTrackingWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 52),
                styleMask: .borderless, backing: .buffered, defer: false
            )
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: ActiveRepoTabBar(titlebarHeight: 52)
                .environment(store).environment(session).glassInterface(transparency: transparency))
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
            @MainActor func click(_ tab: NSView, releaseInside: Bool) throws {
                let point = tab.convert(NSPoint(x: tab.bounds.midX, y: tab.bounds.midY), to: nil)
                @MainActor func event(_ type: NSEvent.EventType, at location: NSPoint) throws -> NSEvent {
                    try #require(NSEvent.mouseEvent(
                        with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                    ))
                }
                window.release = try event(.leftMouseUp, at: releaseInside ? point : NSPoint(x: -1, y: -1))
                tab.mouseDown(with: try event(.leftMouseDown, at: point))
            }
            try click(tabs[1], releaseInside: false)
            #expect(session.selectedDestination == .repository(alpha.id))
            for (index, repo) in [(1, beta), (0, alpha), (1, beta)] {
                try click(tabs[index], releaseInside: true)
                #expect(session.selectedDestination == .repository(repo.id))
                host.layoutSubtreeIfNeeded()
                for (tab, center) in zip(tabs, centers) {
                    #expect(frame.hitTest(center) === tab)
                }
            }
        }
    }

    @Test(arguments: [0, GlassTransparency.standard])
    func mouseWheelScrollsOnlyTheOverflowingTabStrip(transparency: Int) async throws {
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
                .environment(store).environment(session).glassInterface(transparency: transparency))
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

    // Exercise the actual strip monitor. Offscreen windows may not receive
    // forwarded events, so assert the session state rather than delivery counts.
    private final class TabMouseEvent: NSEvent, @unchecked Sendable {
        weak var target: NSWindow?
        var kind: NSEvent.EventType = .otherMouseDown
        var button = 2
        var point = NSPoint.zero
        override var window: NSWindow? { target }
        override var type: NSEvent.EventType { kind }
        override var buttonNumber: Int { button }
        override var locationInWindow: NSPoint { point }
        override var modifierFlags: NSEvent.ModifierFlags { [] }
        override var clickCount: Int { 1 }
    }

    private final class TabInputWindow: NSWindow {
        override func sendEvent(_ event: NSEvent) {
            // Do not let synthetic clicks enter native drag or context menu tracking.
            if event is TabMouseEvent || event.type == .keyDown { return }
            super.sendEvent(event)
        }

        func send(_ type: NSEvent.EventType, at point: NSPoint, button: Int = 2) {
            let event = TabMouseEvent()
            event.target = self
            event.point = point
            event.kind = type
            event.button = button
            NSApplication.shared.sendEvent(event)
        }

        func click(_ point: NSPoint) {
            send(.otherMouseDown, at: point)
            send(.otherMouseUp, at: point)
        }
    }

    private func tabWindow(_ store: AppStore, _ session: WindowSession, width: CGFloat = 840,
                           disabled: Bool = false) -> TabInputWindow {
        let window = TabInputWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 52),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ActiveRepoTabBar(titlebarHeight: 52)
            .environment(store).environment(session).glassInterface().disabled(disabled))
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func tabLabel(_ id: UUID, in window: NSWindow) throws -> NSView {
        let host = try #require(window.contentView)
        return try #require(descendants(host).first { $0.identifier?.rawValue == "repository-tab-\(id)" })
    }

    @Test(arguments: ["icon", "title", "close", "padding"])
    func middleClickClosesOnlyTheBackgroundWorktreeOnRelease(area: String) async throws {
        try await withDemo { persistence, alpha, beta in
            let store = AppStore(persistence: persistence)
            var linked = beta
            linked.parentRepositoryId = alpha.id
            store.repositories = [alpha, linked]
            let session = store.primarySession
            store.openRepository(linked.id, in: session)
            store.openRepository(alpha.id, in: session)
            let window = tabWindow(store, session)
            defer { window.close() }
            let tab = try tabLabel(linked.id, in: window)
            let rect = tab.convert(tab.bounds, to: nil)
            let x = switch area {
            case "icon": rect.minX + 15
            case "close": rect.maxX + 8
            case "padding": rect.maxX + 19
            default: rect.midX
            }
            let point = NSPoint(x: x, y: rect.midY)
            window.send(.otherMouseDown, at: point)
            window.send(.otherMouseDragged, at: NSPoint(x: x + 1, y: rect.midY + 1))
            window.send(.otherMouseDragged, at: NSPoint(x: x + 3, y: rect.midY + 4))
            #expect(session.openTabRepoIds == [linked.id, alpha.id])
            #expect(session.selectedDestination == .repository(alpha.id))
            window.send(.otherMouseUp, at: point)
            #expect(session.openTabRepoIds == [alpha.id])
            window.send(.otherMouseUp, at: point)
            #expect(session.openTabRepoIds == [alpha.id])
            #expect(session.recentRepoIds == [alpha.id])
            #expect(session.selectedDestination == .repository(alpha.id))
        }
    }

    @Test func middleClickIgnoresGapsPinsOtherButtonsAndCancelledGestures() async throws {
        try await withDemo { persistence, alpha, beta in
            let store = AppStore(persistence: persistence)
            store.repositories = [alpha, beta]
            let session = store.primarySession
            store.openRepository(alpha.id)
            store.openRepository(beta.id)
            store.togglePinTab(alpha.id)
            let window = tabWindow(store, session)
            defer { window.close() }
            let tab = try tabLabel(beta.id, in: window)
            let rect = tab.convert(tab.bounds, to: nil)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            let gap = NSPoint(x: rect.minX - 2, y: rect.midY)
            let pinned = try tabLabel(alpha.id, in: window)
            let pin = pinned.convert(NSPoint(x: pinned.bounds.midX, y: pinned.bounds.midY), to: nil)
            window.click(pin)
            window.click(gap)
            window.send(.leftMouseDown, at: point, button: 0)
            window.send(.leftMouseUp, at: point, button: 0)
            window.send(.rightMouseDown, at: point, button: 1)
            window.send(.rightMouseUp, at: point, button: 1)
            for button in [3, 4] {
                window.send(.otherMouseDown, at: point, button: button)
                window.send(.otherMouseUp, at: point, button: button)
            }
            #expect(session.openTabRepoIds == [alpha.id, beta.id])
            #expect(session.selectedDestination == .repository(beta.id))
            for off in [gap, pin, NSPoint(x: point.x + 6, y: point.y)] {
                window.send(.otherMouseDown, at: point)
                window.send(.otherMouseDragged, at: NSPoint(x: point.x + 3, y: point.y))
                window.send(.otherMouseDragged, at: off)
                window.send(.otherMouseUp, at: point)
            }
            let edge = NSPoint(x: rect.minX + 1, y: point.y)
            window.send(.otherMouseDown, at: edge)
            window.send(.otherMouseDragged, at: gap)
            window.send(.otherMouseUp, at: edge)
            window.send(.otherMouseDown, at: point)
            window.send(.otherMouseUp, at: pin)
            window.send(.otherMouseDown, at: point)
            NSApplication.shared.sendEvent(try #require(NSEvent.keyEvent(
                with: .keyDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53
            )))
            window.send(.otherMouseUp, at: point)
            window.send(.otherMouseDown, at: point)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            window.send(.otherMouseUp, at: point)
            #expect(session.openTabRepoIds == [alpha.id, beta.id])
            #expect(session.pinnedTabRepoIds == [alpha.id])
            #expect(session.selectedDestination == .repository(beta.id))
        }
    }

    @Test func middleClickUsesTheOriginatingSessionAndNormalLastTabBehavior() async throws {
        try await withDemo { persistence, alpha, beta in
            let store = AppStore(persistence: persistence)
            store.repositories = [alpha, beta]
            let primary = store.primarySession
            store.openRepository(alpha.id)
            store.openRepository(beta.id)
            let otherID = store.openNewWindow(with: beta.id)
            let other = try #require(store.session(for: otherID))
            let first = tabWindow(store, primary)
            let second = tabWindow(store, other)
            defer { first.close(); second.close() }
            let tab = try tabLabel(beta.id, in: first)
            let peer = try tabLabel(beta.id, in: second)
            let point = tab.convert(NSPoint(x: 12, y: 12), to: nil)
            let otherPoint = peer.convert(NSPoint(x: 12, y: 12), to: nil)
            first.send(.otherMouseDown, at: point)
            second.send(.otherMouseUp, at: otherPoint)
            first.send(.otherMouseUp, at: point)
            #expect(primary.openTabRepoIds == [alpha.id, beta.id])
            #expect(other.openTabRepoIds == [beta.id])
            second.click(otherPoint)
            #expect(store.session(for: otherID) == nil)
            #expect(primary.openTabRepoIds == [alpha.id, beta.id])
            first.click(point)
            #expect(primary.selectedDestination == .repository(alpha.id))
            first.contentView?.layoutSubtreeIfNeeded()
            let last = try tabLabel(alpha.id, in: first)
            first.click(last.convert(NSPoint(x: 12, y: 12), to: nil))
            #expect(primary.selectedDestination == .dashboard)
            #expect(primary.openTabRepoIds.isEmpty)
        }
    }

    @Test func middleClickCannotTransferToAReopenedTabForTheSameRepository() async throws {
        try await withDemo { persistence, alpha, beta in
            let store = AppStore(persistence: persistence)
            store.repositories = [alpha, beta]
            let session = store.primarySession
            store.openRepository(alpha.id)
            store.openRepository(beta.id)
            let window = tabWindow(store, session)
            defer { window.close() }
            let original = try tabLabel(beta.id, in: window)
            let point = original.convert(NSPoint(x: 12, y: 12), to: nil)
            window.send(.otherMouseDown, at: point)
            store.closeTab(beta.id)
            window.contentView?.layoutSubtreeIfNeeded()
            store.openRepository(beta.id)
            window.contentView?.layoutSubtreeIfNeeded()
            let replacement = try tabLabel(beta.id, in: window)
            try #require(replacement !== original)
            window.send(.otherMouseUp, at: point)
            #expect(session.openTabRepoIds == [alpha.id, beta.id])
            #expect(session.selectedDestination == .repository(beta.id))
        }
    }

    @Test func middleClickRespectsDisabledAndScrolledTabBounds() async throws {
        try await withDemo { persistence, alpha, beta in
            let store = AppStore(persistence: persistence)
            store.repositories = [alpha, beta]
            let session = store.primarySession
            store.openRepository(alpha.id)
            store.openRepository(beta.id)
            let disabled = tabWindow(store, session, disabled: true)
            let window = tabWindow(store, session, width: 240)
            defer { disabled.close(); window.close() }
            let inactive = try tabLabel(beta.id, in: disabled)
            disabled.click(inactive.convert(NSPoint(x: 12, y: 12), to: nil))
            let tab = try tabLabel(alpha.id, in: window)
            let scroll = try #require(tab.enclosingScrollView)
            let clip = scroll.contentView
            try #require(clip.documentRect.width > clip.bounds.width)
            let point = tab.convert(NSPoint(x: 12, y: 12), to: nil)
            window.send(.otherMouseDown, at: point)
            let wheel = TabWheelEvent()
            wheel.target = window
            wheel.point = point
            wheel.delta = -1
            NSApplication.shared.sendEvent(wheel)
            #expect(clip.bounds.minX > 0)
            wheel.delta = 1
            NSApplication.shared.sendEvent(wheel)
            #expect(clip.bounds.minX == 0)
            window.send(.otherMouseUp, at: point)
            wheel.delta = -1
            NSApplication.shared.sendEvent(wheel)
            let hidden = tab.convert(NSPoint(x: 2, y: 12), to: nil)
            try #require(!scroll.visibleRect.contains(scroll.convert(hidden, from: nil)))
            window.click(hidden)
            #expect(session.openTabRepoIds == [alpha.id, beta.id])
            let visible = tab.convert(NSPoint(x: tab.bounds.maxX - 6, y: 12), to: nil)
            window.click(visible)
            #expect(session.openTabRepoIds == [beta.id])
        }
    }

    @Test(arguments: [0, GlassTransparency.standard])
    func diffDisclosureKeepsSelectionAndExpandsEachGapIndependently(transparency: Int) async throws {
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
            let host = NSHostingView(rootView: DiffView(files: [file]).glassInterface(transparency: transparency))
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
