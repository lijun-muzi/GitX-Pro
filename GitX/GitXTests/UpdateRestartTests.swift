import Foundation
import Testing
@testable import GitX

struct UpdateRestartTests {
    @MainActor
    @Test func restartWaitsForDismissalAndRunsOnlyOnce() throws {
        let updater = AppUpdater()
        let url = AppUpdateService.releasesPageURL
        let release = AppReleaseInfo(
            tagName: "v1.0.0", version: try #require(AppVersion("1.0.0")),
            title: "GitX", notes: "", releasePageURL: url, publishedAt: nil,
            assetName: "GitX.dmg", assetSize: 0, expectedSHA256: String(repeating: "0", count: 64), isDMG: true
        )
        updater.phase = .readyToInstall(
            release: release, stagedAppURL: nil, downloadedFileURL: url, targetAppURL: nil, manualReason: nil
        )
        updater.showUpdateSheet = true
        var restarts = 0
        updater.dismissForRestart(release: release) { restarts += 1 }
        #expect(!updater.showUpdateSheet)
        #expect(restarts == 0)
        #expect(updater.isBusy)
        updater.updateSheetDidDismiss()
        updater.updateSheetDidDismiss()
        #expect(restarts == 1)
    }

    @Test(arguments: [true, false])
    func swapRequiresOldProcessToExit(stillRunning: Bool) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("GitX test's \(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let staging = root.appendingPathComponent("stage")
        let new = staging.appendingPathComponent("GitX-Pro.app")
        let old = root.appendingPathComponent("GitX-Pro.app")
        for app in [old, new] {
            try fm.createDirectory(at: app, withIntermediateDirectories: true)
            try Data((app == old ? "old" : "new").utf8).write(to: app.appendingPathComponent("version"))
        }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        let pid = stillRunning ? ProcessInfo.processInfo.processIdentifier : child.processIdentifier
        let script = AppUpdateService.swapScript(
            stagedAppURL: new, targetAppURL: old, stagingDir: staging, pid: pid
        )
        // Keep all real file operations inside the fixture. Record launches instead of opening an app.
        let helper = Process()
        helper.currentDirectoryURL = root
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = ["-c", """
        sleep() { :; }
        record_open() { printf '%s\\n' "$@" >> launches; }
        \(script.replacingOccurrences(of: "/usr/bin/open", with: "record_open"))
        """]
        try helper.run()
        helper.waitUntilExit()
        #expect(helper.terminationStatus == (stillRunning ? 75 : 0))
        let version = try String(contentsOf: old.appendingPathComponent("version"), encoding: .utf8)
        #expect(version == (stillRunning ? "old" : "new"))
        #expect(fm.fileExists(atPath: new.path) == stillRunning)
        let launches = root.appendingPathComponent("launches")
        if stillRunning {
            #expect(!fm.fileExists(atPath: launches.path))
        } else {
            let arguments = try String(contentsOf: launches, encoding: .utf8)
            #expect(arguments == old.path + "\n")
        }
    }
}
