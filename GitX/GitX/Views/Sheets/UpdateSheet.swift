import AppKit
import SwiftUI

struct UpdateSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme

    private var updater: AppUpdater { store.updater }

    var body: some View {
        if case .upToDate = updater.phase {
            VStack(spacing: 20) {
                headerView
                footerView
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 20)
            .frame(width: 420)
            .fixedSize(horizontal: false, vertical: true)
            .background(AmbientCanvasBackground(accentIndex: headerAccentIndex))
            .onExitCommand { dismiss() }
        } else {
            GlassSheetContainer(accentIndex: headerAccentIndex) {
                headerView
            } content: {
                contentView
            } footer: {
                footerView
            }
            .frame(width: 520, height: sheetHeight)
            .interactiveDismissDisabled(isInstalling)
        }
    }

    private var isInstalling: Bool {
        if case .installing = updater.phase { return true }
        return false
    }

    private var headerAccentIndex: Int {
        switch updater.phase {
        case .upToDate: return 3
        case .readyToInstall: return 3
        case .failed: return 0
        default: return 1
        }
    }

    private var headerSymbol: String {
        switch updater.phase {
        case .checking: return "arrow.triangle.2.circlepath"
        case .upToDate: return "checkmark.seal.fill"
        case .available: return "sparkles"
        case .downloading: return "arrow.down.circle.fill"
        case .verifying: return "checkmark.shield.fill"
        case .staging: return "shippingbox.fill"
        case .readyToInstall: return "checkmark.circle.fill"
        case .installing: return "arrow.clockwise.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .idle: return "arrow.down.circle.fill"
        }
    }

    private var headerTitle: String {
        switch updater.phase {
        case .checking:
            return lang.t("正在检查更新", "Checking for Updates")
        case .upToDate:
            return lang.t("已是最新版本", "You're Up to Date")
        case .available(let release):
            return lang.t("发现新版本 v\(release.version.normalizedString)", "New Version Available: v\(release.version.normalizedString)")
        case .downloading(let release, _, _):
            return lang.t("正在下载 v\(release.version.normalizedString)", "Downloading v\(release.version.normalizedString)")
        case .verifying:
            return lang.t("正在校验安装包", "Verifying Installer")
        case .staging:
            return lang.t("正在准备更新", "Preparing Update")
        case .readyToInstall(let release, _, _, let targetAppURL, _):
            return targetAppURL != nil
                ? lang.t("v\(release.version.normalizedString) 已就绪", "v\(release.version.normalizedString) Ready to Install")
                : lang.t("v\(release.version.normalizedString) 下载完成", "v\(release.version.normalizedString) Downloaded")
        case .installing:
            return lang.t("正在安装并重启", "Installing & Restarting")
        case .failed:
            return lang.t("更新遇到问题", "Update Error")
        case .idle:
            return lang.t("软件更新", "Software Update")
        }
    }

    private var headerSubtitle: String {
        switch updater.phase {
        case .checking:
            return lang.t("发现新版本后会自动安装并重启 GitX-Pro", "New releases install automatically and restart GitX-Pro.")
        case .upToDate(let current):
            return "GitX-Pro v\(current)"
        case .available(let release):
            var parts = ["v\(updater.currentVersionString) → v\(release.version.normalizedString)"]
            if release.assetSize > 0 {
                parts.append(formattedBytes(release.assetSize))
            }
            if let date = release.publishedAt {
                parts.append(DateDisplay.compactDateTimeString(from: date, language: lang))
            }
            return parts.joined(separator: "  ·  ")
        case .downloading(let release, _, _):
            return release.assetName
        case .verifying:
            return lang.t("校验 SHA-256 哈希以确保文件完整", "Checking SHA-256 checksum for integrity")
        case .staging:
            return lang.t("正在验证 GitX-Pro 安装包...", "Validating GitX-Pro.app...")
        case .readyToInstall(_, _, _, let targetAppURL, _):
            return targetAppURL != nil
                ? lang.t("重启后将自动完成替换并启动新版", "GitX-Pro will replace itself and relaunch automatically")
                : lang.t("请打开安装包手动拖入 Applications", "Open the installer to finish updating manually")
        case .installing:
            return lang.t("请稍候，GitX-Pro 将在数秒内重新打开", "Please wait, GitX-Pro will reopen in a few seconds")
        case .failed:
            return lang.t("您可以重试或直接前往浏览器下载", "You can retry or download from your browser")
        case .idle:
            return "v\(updater.currentVersionString)"
        }
    }

    private var sheetHeight: CGFloat {
        switch updater.phase {
        case .available: return 520
        case .readyToInstall(_, _, _, let target, let reason): return target == nil || reason != nil ? 350 : 300
        case .failed: return 310
        case .downloading: return 290
        default: return 260
        }
    }

    private var headerView: some View {
        HStack(spacing: 12) {
            GlassSheetBadgeIcon(symbol: headerSymbol, accentIndex: headerAccentIndex)
            VStack(alignment: .leading, spacing: 2) {
                Text(headerTitle)
                    .font(.system(size: 16.5, weight: .bold, design: .rounded))
                Text(headerSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var contentView: some View {
        switch updater.phase {
        case .idle, .checking:
            centeredStatusCard {
                ProgressView()
                    .controlSize(.regular)
                Text(lang.t("正在查询 \(AppUpdateService.repository) 最新发布...", "Checking latest release of \(AppUpdateService.repository)..."))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }

        case .upToDate:
            EmptyView()

        case .available(let release):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    StatusBadgePill(
                        text: "v\(updater.currentVersionString)",
                        tint: .secondary
                    )
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    StatusBadgePill(
                        text: "v\(release.version.normalizedString)",
                        icon: "sparkles",
                        tint: Color(hex: 0x4A8EF7),
                        filled: true
                    )
                    Spacer()
                    StatusBadgePill(text: "SHA-256", icon: "checkmark.shield", tint: Color(hex: 0x10B981))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(lang.t("更新内容", "Release Notes"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    SlimScrollView {
                        ReleaseNotesView(notes: release.notes, version: release.version.normalizedString)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(15)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        GitXTheme.subtleFill(scheme: scheme),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(GitXTheme.cardBorder(scheme: scheme), lineWidth: 1)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        case .downloading(_, let written, let total):
            let progress = UpdateDownloadProgress(written: written, total: total)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(progress.status(language: lang))
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if let percent = progress.percent {
                        Text(percent)
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                Group {
                    if let fraction = progress.fraction {
                        ProgressView(value: fraction)
                            .progressViewStyle(DownloadBarStyle())
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
                .frame(height: 16)
                .accessibilityLabel(progress.status(language: lang))

                HStack {
                    if let size = progress.sizeDescription(language: lang) {
                        Text(size)
                            .monospacedDigit()
                    }
                    Spacer()
                    Text(lang.t("下载完成后自动校验完整性", "Integrity is checked after download"))
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            .glassCard(cornerRadius: 14, padding: 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .verifying:
            centeredStatusCard {
                ProgressView()
                    .controlSize(.regular)
                Text(lang.t("正在校验 SHA-256 完整性...", "Verifying SHA-256 checksum..."))
                    .font(.system(size: 13, weight: .medium))
            }

        case .staging:
            centeredStatusCard {
                ProgressView()
                    .controlSize(.regular)
                Text(lang.t("正在解压并准备新版 GitX-Pro.app...", "Extracting and staging new GitX-Pro.app..."))
                    .font(.system(size: 13, weight: .medium))
            }

        case .readyToInstall(let release, _, let downloadedFileURL, let targetAppURL, let manualReason):
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: targetAppURL != nil ? "checkmark.circle.fill" : "arrow.down.doc.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(targetAppURL != nil ? Color(hex: 0x10B981) : Color(hex: 0x4A8EF7))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(targetAppURL != nil
                             ? lang.t("GitX-Pro v\(release.version.normalizedString) 已准备就绪", "GitX-Pro v\(release.version.normalizedString) is ready to install")
                             : lang.t("安装包已下载完成", "Installer downloaded"))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(downloadedFileURL.lastPathComponent)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let targetAppURL {
                    Text(lang.t("将自动替换：\(targetAppURL.path)", "Will replace: \(targetAppURL.path)"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                if let manualReason {
                    Text(manualReason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .glassCard(cornerRadius: 14, padding: 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

        case .installing:
            centeredStatusCard {
                ProgressView()
                    .controlSize(.regular)
                Text(lang.t("正在替换应用并重启 GitX-Pro...", "Replacing app bundle and relaunching GitX-Pro..."))
                    .font(.system(size: 13, weight: .medium))
            }

        case .failed(let message, _):
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color(hex: 0xEF4444))
                        .padding(.top, 1)
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(hex: 0xEF4444))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Color(hex: 0xEF4444).opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(hex: 0xEF4444).opacity(0.28), lineWidth: 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private var footerView: some View {
        HStack(spacing: 10) {
            switch updater.phase {
            case .available(let release):
                Button(lang.t("跳过此版本", "Skip This Version")) {
                    store.skipUpdateVersion(release.version.normalizedString)
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .regular))

                Spacer()

                Button(lang.t("稍后提醒", "Later")) {
                    dismiss()
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                .keyboardShortcut(.cancelAction)

                Button {
                    updater.startDownloadAndStage(for: release)
                } label: {
                    Label(lang.t("下载并更新", "Download & Update"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(GlassPrimaryButtonStyle(accentIndex: 1, size: .regular))
                .keyboardShortcut(.defaultAction)

            case .downloading, .verifying, .staging:
                Spacer()
                Button(lang.t("取消下载", "Cancel")) {
                    updater.cancelDownload()
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                .keyboardShortcut(.cancelAction)

            case .readyToInstall(_, _, _, let targetAppURL, _):
                if targetAppURL != nil {
                    Button(lang.t("打开安装包", "Open Installer")) {
                        updater.openDownloadedInstaller()
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))

                    Spacer()

                    Button(lang.t("稍后重启", "Later")) {
                        dismiss()
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                    .keyboardShortcut(.cancelAction)

                    Button {
                        updater.installPreparedUpdate()
                    } label: {
                        Label(lang.t("立即重启并更新", "Restart & Update"), systemImage: "arrow.clockwise.circle.fill")
                    }
                    .buttonStyle(GlassPrimaryButtonStyle(accentIndex: 3, size: .regular))
                    .keyboardShortcut(.defaultAction)
                } else {
                    Spacer()

                    Button(lang.t("关闭", "Close")) {
                        dismiss()
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                    .keyboardShortcut(.cancelAction)

                    Button {
                        updater.openDownloadedInstaller()
                    } label: {
                        Label(lang.t("打开安装包", "Open Installer"), systemImage: "arrow.up.forward.square")
                    }
                    .buttonStyle(GlassPrimaryButtonStyle(accentIndex: 1, size: .regular))
                    .keyboardShortcut(.defaultAction)
                }

            case .failed(_, let release):
                Button {
                    updater.openReleasesPage()
                } label: {
                    Label(lang.t("在浏览器中下载", "Open in Browser"), systemImage: "safari")
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .regular))

                Spacer()

                Button(lang.t("关闭", "Close")) {
                    dismiss()
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                .keyboardShortcut(.cancelAction)

                Button {
                    if let release {
                        updater.startDownloadAndStage(for: release)
                    } else {
                        Task { await store.checkForUpdates(manual: true, openSheet: true) }
                    }
                } label: {
                    Label(lang.t("重试", "Retry"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(GlassPrimaryButtonStyle(accentIndex: 1, size: .regular))
                .keyboardShortcut(.defaultAction)

            case .installing:
                Spacer()
                ProgressView()
                    .controlSize(.small)
                Text(lang.t("正在重启...", "Relaunching..."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

            case .idle, .checking, .upToDate:
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text(lang.t("好", "OK"))
                        .frame(minWidth: 50)
                }
                .buttonStyle(GlassPrimaryButtonStyle(accentIndex: headerAccentIndex, size: .regular))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func centeredStatusCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 10) {
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassCard(cornerRadius: 14, padding: 16)
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// The native linear indicator eases towards its target and can lag behind
// short transfers. Size the fill from the same sample as the percentage.
private struct DownloadBarStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { track in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.accentColor)
                        .frame(width: track.size.width * (configuration.fractionCompleted ?? 0))
                }
        }
        .frame(height: 8)
    }
}

struct UpdateDownloadProgress {
    let written: Int64
    let total: Int64

    // Use the system's indeterminate bar until we have both a byte and a size.
    var fraction: Double? {
        guard written > 0, total > 0 else { return nil }
        return min(1, Double(written) / Double(total))
    }

    var percent: String? {
        guard let fraction else { return nil }
        if written >= total { return "100%" }
        if fraction < 0.01 { return "<1%" }
        return "\(Int(Double(written) * 100 / Double(total)))%"
    }

    func status(language: AppLanguage) -> String {
        written > 0 ? language.t("下载进度", "Download Progress") : language.t("正在连接…", "Connecting…")
    }

    func sizeDescription(language: AppLanguage) -> String? {
        func size(_ value: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
        }
        if written <= 0 {
            return total > 0 ? language.t("安装包 \(size(total))", "Installer \(size(total))") : nil
        }
        if total <= 0 { return language.t("已下载 \(size(written))", "\(size(written)) downloaded") }
        return "\(size(written)) / \(size(total))"
    }
}
