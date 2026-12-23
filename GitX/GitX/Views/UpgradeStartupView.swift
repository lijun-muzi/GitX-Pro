import AppKit
import Darwin
import SwiftUI

// The v0.1.2 and v0.1.3 helpers launch with open -n after 15 s even if
// AppKit refused to quit. Keep the shared catalog closed until the old app exits.
enum UpgradePredecessor {
    static func matches(current: URL, candidate: URL, launchedEarlier: Bool) -> Bool {
        guard launchedEarlier else { return false }
        let target = current.standardizedFileURL
        let other = candidate.standardizedFileURL
        if target.path == other.path { return true }
        // The legacy updater redirects read-only installs to /Applications.
        if target.path == "/Applications/GitX-Pro.app",
           other.path.hasPrefix("/Volumes/") || other.path.contains("/AppTranslocation/") {
            return true
        }
        // Launch Services may follow the old bundle when the installer renames it.
        let name = other.deletingPathExtension().lastPathComponent
        let prefix = ".GitX-Pro-update-backup-"
        guard target.deletingLastPathComponent().path == other.deletingLastPathComponent().path,
              other.pathExtension == "app", name.hasPrefix(prefix) else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    // Launch Services does not always supply launchDate (e.g. direct executable launches).
    static func startTime(pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    @MainActor
    static func find() -> NSRunningApplication? {
        let current = NSRunningApplication.current
        guard let id = current.bundleIdentifier, id == AppUpdateService.expectedBundleIdentifier,
              let target = current.bundleURL,
              !target.path.contains("/DerivedData/"),
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return nil }
        let launched = startTime(pid: current.processIdentifier) ?? current.launchDate
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first { app in
            guard app.processIdentifier != current.processIdentifier, !app.isTerminated,
                  let url = app.bundleURL,
                  let date = startTime(pid: app.processIdentifier) ?? app.launchDate,
                  let launched else { return false }
            return matches(current: target, candidate: url, launchedEarlier: date < launched)
        }
    }
}

struct UpgradeStartupView: View {
    let onReady: () -> Void
    @State private var previous: NSRunningApplication?
    @State private var lang = AppLanguage.zhHans
    @State private var requestedQuit = false
    @State private var confirmForceQuit = false
    @State private var quitFailed = false

    var body: some View {
        ZStack {
            AmbientCanvasBackground(accentIndex: 1)
            if let previous {
                recoveryCard(previous)
            } else {
                ProgressView()
            }
        }
        .task {
            while !Task.isCancelled {
                guard let app = UpgradePredecessor.find() else {
                    onReady()
                    return
                }
                lang = RepoStorePersistence.shared.loadSettings().language
                previous = app
                requestedQuit = false
                quitFailed = false
                while !app.isTerminated {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                }
                confirmForceQuit = false
                previous = nil
            }
        }
    }

    private func recoveryCard(_ app: NSRunningApplication) -> some View {
        let pid = app.processIdentifier
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                GlassSheetBadgeIcon(symbol: "arrow.triangle.2.circlepath", accentIndex: 1)
                Text(lang.t("另一个 GitX-Pro 仍在运行", "Another GitX-Pro is still running"))
                    .font(.title3.bold())
                Spacer()
                Text("PID \(pid)").foregroundStyle(.secondary).monospacedDigit()
            }
            Text(lang.t(
                "为避免两个实例同时修改仓库列表和设置，请先保存另一窗口的工作并退出。它退出后，这里会自动打开工作区。",
                "Save your work and quit the other copy to prevent conflicting changes to your repositories and settings. Your workspace will open automatically when it exits."
            ))
            .fixedSize(horizontal: false, vertical: true)
            if requestedQuit {
                Text(lang.t(
                    "如果另一窗口卡在“正在安装并重启”，请先确认没有 Git 操作正在执行，再考虑强制退出。",
                    "If the other window is stuck installing, make sure no Git operation is running before forcing it to quit."
                ))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if quitFailed {
                Text(lang.t("无法退出另一实例，请在“活动监视器”中检查 PID \(pid)。",
                            "Could not quit the other copy. Check PID \(pid) in Activity Monitor."))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(lang.t("退出当前实例", "Quit This Copy")) { NSApp.terminate(nil) }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                Spacer()
                if requestedQuit {
                    Button(lang.t("强制退出另一实例…", "Force Quit Other Copy…")) {
                        confirmForceQuit = true
                    }
                    .buttonStyle(GlassDestructiveButtonStyle(filled: false, size: .regular))
                } else {
                    Button(lang.t("请求另一实例退出", "Ask Other Copy to Quit")) {
                        guard !app.isTerminated else { return }
                        app.terminate()
                        requestedQuit = true
                    }
                    .buttonStyle(GlassPrimaryButtonStyle(accentIndex: 1, size: .regular))
                }
            }
        }
        .glassCard(cornerRadius: 18, padding: 24)
        .frame(width: 520)
        .alert(lang.t("强制退出 GitX（PID \(pid)）？", "Force quit GitX-Pro (PID \(pid))?"),
               isPresented: $confirmForceQuit) {
            Button(lang.t("取消", "Cancel"), role: .cancel) {}
            Button(lang.t("强制退出", "Force Quit"), role: .destructive) {
                guard !app.isTerminated, app == UpgradePredecessor.find() else { return }
                quitFailed = !app.forceTerminate()
            }
        } message: {
            Text(lang.t("可能丢失另一实例中尚未保存的内容，并中断正在执行的操作。",
                        "Unsaved work in the other copy may be lost and running operations interrupted."))
        }
    }
}
