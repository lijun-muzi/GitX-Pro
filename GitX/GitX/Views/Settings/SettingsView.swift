import AppKit
import SwiftUI

struct SettingsView: View {
    @Environment(\.isGlassUI) private var glass
    @Environment(AppStore.self) private var store
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme

    @State private var selectedTab: SettingsTab = .general
    @State private var gitVersionText = ""
    @State private var gitPathText = ""
    @State private var testResultText: String?
    @State private var testSucceeded = false
    @State private var isTestingAI = false

    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general
        case git
        case ai

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .general: return "gearshape.fill"
            case .git: return "key.fill"
            case .ai: return "sparkles"
            }
        }

        func title(in lang: AppLanguage) -> String {
            switch self {
            case .general: return lang.t("通用", "General")
            case .git: return lang.t("Git 与 SSH", "Git & SSH")
            case .ai: return lang.t("AI 助手", "AI Assistant")
            }
        }
    }

    private var accentIndex: Int {
        selectedTab == .general ? 1 : 5
    }

    var body: some View {
        ZStack {
            AppWindowBackground(style: store.settings.backgroundStyle, accentIndex: accentIndex)

            VStack(spacing: 0) {
                // Custom Header Bar aligned cleanly beside macOS traffic lights
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(glass ? AnyShapeStyle(GlassPalette.primaryButton) : AnyShapeStyle(GitXTheme.accentGradient(for: accentIndex)))
                                .frame(width: 24, height: 24)
                                .shadow(color: glass ? .clear : GitXTheme.accentColor(for: accentIndex).opacity(0.32), radius: 5, x: 0, y: 2)
                            Image(systemName: selectedTab.icon)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        Text(lang.t("设置", "Settings"))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)
                    }

                    Spacer()

                    GlassPillSegmentedControl(
                        options: SettingsTab.allCases,
                        selection: $selectedTab,
                        label: { $0.title(in: lang) },
                        icon: { $0.icon },
                        isNavigation: true
                    )
                    .fixedSize()
                }
                .padding(.leading, 76)
                .padding(.trailing, 20)
                .padding(.top, 8)
                .padding(.bottom, 6)

                SlimScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch selectedTab {
                        case .general:
                            generalContent
                                .transition(.opacity.combined(with: .offset(y: 4)))
                        case .git:
                            GitAccessSettings()
                        case .ai:
                            aiContent
                                .transition(.opacity.combined(with: .offset(y: 4)))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                }
                .id(selectedTab)
                .background { if glass { GlassPalette(scheme: scheme).canvas } }
                .clipped()
                .contentShape(Rectangle())
            }
            .ignoresSafeArea(edges: .top)
        }
        .frame(width: 620, height: 520)
        .background(SettingsWindowConfigurator(themeMode: store.settings.themeMode))
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: selectedTab)
        .task {
            gitPathText = await GitRunner.shared.gitPath ?? ""
            gitVersionText = await GitRunner.shared.versionString()
        }
    }

    // MARK: - General Tab

    private var generalContent: some View {
        @Bindable var bindableStore = store

        return VStack(alignment: .leading, spacing: 14) {
            // Card 1: Appearance & Experience
            VStack(alignment: .leading, spacing: 14) {
                SettingsCardHeader(
                    title: lang.t("外观与体验", "Appearance & Experience"),
                    icon: "paintbrush.fill",
                    tint: Color(hex: 0x4A8EF7)
                )

                // Language Row
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("界面语言", "Language"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(lang.t("实时切换全应用显示语言", "Switch app display language immediately"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    GlassPillSegmentedControl(
                        options: AppLanguage.allCases,
                        selection: Binding(
                            get: { store.settings.language },
                            set: { newLang in
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    store.setLanguage(newLang)
                                }
                            }
                        ),
                        label: { $0.displayName }
                    )
                    .fixedSize()
                }

                cardDivider

                // Theme Mode Row
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("主题模式", "Theme Mode"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(lang.t("支持浅色、深色或跟随系统", "Light, dark, or match system appearance"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    GlassPillSegmentedControl(
                        options: AppThemeMode.allCases,
                        selection: Binding(
                            get: { store.settings.themeMode },
                            set: { newMode in
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    store.setThemeMode(newMode)
                                }
                            }
                        ),
                        label: { $0.label(in: lang) },
                        icon: { themeIcon(for: $0) }
                    )
                    .fixedSize()
                }

                cardDivider

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("应用底色", "App Background"))
                            .font(.system(size: 13, weight: .medium))
                        Text(lang.t("更改窗口底色，代码区保持实底", "Change the window background and keep code areas solid"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    GlassPillSegmentedControl(
                        options: AppBackgroundStyle.allCases,
                        selection: Binding(
                            get: { store.settings.backgroundStyle },
                            set: { store.setBackgroundStyle($0) }
                        ),
                        label: { $0.label(in: lang) }
                    )
                    .fixedSize()
                }

                cardDivider

                GlassTransparencyRow()

                cardDivider

                // Changes View Mode Row
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("文件状态视图", "Changes View Mode"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(lang.t("选择 Git 原生暂存区或文件级变更列表分组", "Choose Git staging area or file-level changelists"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    GlassPillSegmentedControl(
                        options: ChangesViewMode.allCases,
                        selection: Binding(
                            get: { store.settings.changesViewMode },
                            set: { newMode in
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    store.setChangesViewMode(newMode)
                                }
                            }
                        ),
                        label: { $0.title(in: lang) },
                        icon: { $0.icon }
                    )
                    .fixedSize()
                }

                cardDivider

                // Auto Refresh Row
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lang.t("自动监听本地文件改动", "Auto-watch Local Changes"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(lang.t("通过 FSEvents 实时刷新工作区状态", "Refresh workspace status via FSEvents"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Toggle("", isOn: $bindableStore.settings.autoRefreshEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Color(hex: 0x4A8EF7))
                        .onChange(of: store.settings.autoRefreshEnabled) { _, _ in
                            store.saveSettings()
                        }
                }
            }
            .glassCard(cornerRadius: 18, padding: 16)

            // Card 2: Git Environment
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SettingsCardHeader(
                        title: lang.t("Git 环境", "Git Environment"),
                        icon: "terminal.fill",
                        tint: Color(hex: 0x39B87A)
                    )
                    Spacer()
                    Button {
                        selectedTab = .git
                    } label: {
                        Label(lang.t("全局身份与 SSH 密钥", "Git Identity & SSH Keys"), systemImage: "key")
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                }

                HStack(spacing: 12) {
                    Text(lang.t("Git 路径", "Git Path"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if gitPathText.isEmpty {
                        StatusBadgePill(
                            text: lang.t("未检测到", "Not detected"),
                            icon: "exclamationmark.triangle.fill",
                            tint: Color(hex: 0xF59E0B)
                        )
                    } else {
                        Text(gitPathText)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(GitXTheme.subtleFill(scheme: scheme), in: Capsule(style: .continuous))
                    }
                }

                cardDivider

                HStack(spacing: 12) {
                    Text(lang.t("Git 版本", "Git Version"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(gitVersionText.isEmpty ? lang.t("检测中...", "Detecting...") : gitVersionText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(GitXTheme.subtleFill(scheme: scheme), in: Capsule(style: .continuous))
                }
            }
            .glassCard(cornerRadius: 18, padding: 16)

            // Card 3: Software Updates
            softwareUpdatesCard
        }
    }

    private var softwareUpdatesCard: some View {
        let updater = store.updater
        let isChecking: Bool = {
            if case .checking = updater.phase { return true }
            return false
        }()

        return VStack(alignment: .leading, spacing: 14) {
            SettingsCardHeader(
                title: lang.t("软件更新", "Software Updates"),
                icon: "arrow.down.circle.fill",
                tint: Color(hex: 0xF06A4E)
            )

            // Version & Check Row
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(lang.t("当前版本", "Current Version"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        Text("v\(updater.currentVersionString)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(GitXTheme.subtleFill(scheme: scheme), in: Capsule(style: .continuous))
                    }

                    updateStatusBadge
                }

                Spacer(minLength: 8)

                if let available = updater.availableUpdate {
                    Button {
                        store.bringPrimaryWindowToFront()
                        updater.showUpdateSheet = true
                    } label: {
                        Label(
                            lang.t("查看更新 v\(available.version.normalizedString)", "View v\(available.version.normalizedString)"),
                            systemImage: "sparkles"
                        )
                    }
                    .buttonStyle(GlassPrimaryButtonStyle(accentIndex: 0, size: .regular))
                } else {
                    Button {
                        Task {
                            store.bringPrimaryWindowToFront()
                            await store.checkForUpdates(manual: true, openSheet: true)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isChecking {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(isChecking ? lang.t("检查中...", "Checking...") : lang.t("检查更新", "Check for Updates"))
                        }
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .regular))
                    .disabled(isChecking)
                }
            }

            cardDivider

            // Auto Check Toggle Row
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(lang.t("启动时自动检查更新", "Check for Updates on Launch"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(lang.t("登录 gh 后可检查私有仓库。启动时只提醒，手动检查会自动安装并重启。", "Requires gh login. Launch checks notify only. Manual checks install and restart."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Toggle(
                    "",
                    isOn: Binding(
                        get: { store.settings.autoCheckUpdates },
                        set: { store.setAutoCheckUpdates($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Color(hex: 0xF06A4E))
            }

            cardDivider

            HStack {
                Button {
                    updater.openReleasesPage()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.forward.square")
                            .font(.system(size: 11, weight: .semibold))
                        Text(lang.t("在 GitHub Releases 查看所有版本", "View All Releases on GitHub"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Color(hex: 0x4A8EF7))
                }
                .buttonStyle(.plain)

                Spacer()

                if let lastChecked = updater.lastCheckedAt {
                    Text(lang.t("上次检查：\(DateDisplay.relativeString(from: lastChecked, language: lang))", "Last checked: \(DateDisplay.relativeString(from: lastChecked, language: lang))"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .glassCard(cornerRadius: 18, padding: 16)
    }

    @ViewBuilder
    private var updateStatusBadge: some View {
        switch store.updater.phase {
        case .checking:
            Text(lang.t("正在检查最新版本...", "Checking latest release..."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .upToDate:
            StatusBadgePill(
                text: lang.t("已是最新版本", "Up to date"),
                icon: "checkmark.circle.fill",
                tint: Color(hex: 0x10B981)
            )
        case .available(let release):
            StatusBadgePill(
                text: lang.t("发现新版本 v\(release.version.normalizedString)", "Update available: v\(release.version.normalizedString)"),
                icon: "sparkles",
                tint: Color(hex: 0xF06A4E)
            )
        case .downloading, .verifying, .staging, .installing:
            StatusBadgePill(
                text: lang.t("正在更新中...", "Updating..."),
                icon: "arrow.down.circle.fill",
                tint: Color(hex: 0x4A8EF7)
            )
        case .readyToInstall(let release, _, _, _, _):
            StatusBadgePill(
                text: lang.t("v\(release.version.normalizedString) 已下载就绪", "v\(release.version.normalizedString) ready to install"),
                icon: "checkmark.circle.fill",
                tint: Color(hex: 0x10B981)
            )
        case .failed(let message, _):
            StatusBadgePill(
                text: message,
                icon: "exclamationmark.triangle.fill",
                tint: Color(hex: 0xEF4444)
            )
            .lineLimit(1)
        case .idle:
            Text(lang.t("来源：github.com/\(AppUpdateService.repository)/releases", "Source: github.com/\(AppUpdateService.repository)/releases"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - AI Assistant Tab

    private var aiContent: some View {
        @Bindable var bindableStore = store
        let aiTint = Color(hex: 0x8A63F2)

        return VStack(alignment: .leading, spacing: 14) {
            // Card 1: AI Commit Message Generation
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    SettingsCardHeader(
                        title: lang.t("AI 自动生成提交信息", "AI Commit Message Generation"),
                        icon: "sparkles",
                        tint: aiTint
                    )
                    Spacer()
                    Toggle("", isOn: $bindableStore.settings.aiConfig.isEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(aiTint)
                        .onChange(of: store.settings.aiConfig.isEnabled) { _, _ in
                            store.saveSettings()
                        }
                }

                // Service Preset Row
                HStack(spacing: 12) {
                    Text(lang.t("服务预设", "Provider Preset"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    GlassPillSegmentedControl(
                        options: AIProviderPreset.allCases,
                        selection: Binding(
                            get: { store.settings.aiConfig.preset },
                            set: { newPreset in
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    store.settings.aiConfig.preset = newPreset
                                    store.settings.aiConfig.baseURL = newPreset.defaultBaseURL
                                    store.settings.aiConfig.model = newPreset.defaultModel
                                    store.saveSettings()
                                }
                            }
                        ),
                        label: { presetShortLabel($0) }
                    )
                    .fixedSize()
                }

                cardDivider

                // Styled Input Fields
                VStack(spacing: 10) {
                    SettingsInputRow(label: "Base URL") {
                        TextField("http://localhost:11434/v1", text: $bindableStore.settings.aiConfig.baseURL)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .onChange(of: store.settings.aiConfig.baseURL) { _, _ in store.saveSettings() }
                    }

                    SettingsInputRow(label: lang.t("模型名称", "Model Name")) {
                        TextField(store.settings.aiConfig.preset.defaultModel, text: $bindableStore.settings.aiConfig.model)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .onChange(of: store.settings.aiConfig.model) { _, _ in store.saveSettings() }
                    }

                    SettingsInputRow(label: "API Key") {
                        SecureField(
                            lang.t("Ollama 本地可留空", "Optional for local Ollama"),
                            text: $bindableStore.settings.aiConfig.apiKey
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .onChange(of: store.settings.aiConfig.apiKey) { _, _ in store.saveSettings() }
                    }
                }

                cardDivider

                // Test Connection Row
                HStack(spacing: 10) {
                    Button {
                        Task { await testAIConnection() }
                    } label: {
                        HStack(spacing: 6) {
                            if isTestingAI {
                                ProgressView()
                                    .controlSize(.mini)
                                    .colorInvert()
                                    .brightness(1)
                            } else {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            Text(isTestingAI ? lang.t("测试中...", "Testing...") : lang.t("测试连接", "Test Connection"))
                        }
                    }
                    .buttonStyle(GlassPrimaryButtonStyle(accentIndex: 5, size: .regular))
                    .disabled(isTestingAI)

                    if let testResultText {
                        StatusBadgePill(
                            text: testResultText,
                            icon: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            tint: testSucceeded ? Color(hex: 0x10B981) : Color(hex: 0xEF4444)
                        )
                        .lineLimit(2)
                    }

                    Spacer()
                }
            }
            .glassCard(cornerRadius: 18, padding: 16)

            // Card 2: System Prompt
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    SettingsCardHeader(
                        title: "System Prompt",
                        icon: "text.alignleft",
                        tint: aiTint
                    )
                    Spacer()
                    Button {
                        store.settings.aiConfig.systemPrompt = AIConfig.defaultSystemPrompt
                        store.saveSettings()
                    } label: {
                        Label(lang.t("恢复默认", "Reset Default"), systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
                }

                TextEditor(text: $bindableStore.settings.aiConfig.systemPrompt)
                    .font(.system(size: 11.5, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(height: 132)
                    .padding(10)
                    .background(GitXTheme.subtleFill(scheme: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(GitXTheme.cardBorder(scheme: scheme), lineWidth: 1)
                    }
                    .onChange(of: store.settings.aiConfig.systemPrompt) { _, _ in
                        store.saveSettings()
                    }
            }
            .glassCard(cornerRadius: 18, padding: 16)
        }
    }

    // MARK: - Helpers

    private var cardDivider: some View {
        Rectangle()
            .fill(GitXTheme.cardBorder(scheme: scheme))
            .frame(height: 1)
    }

    private func themeIcon(for mode: AppThemeMode) -> String {
        switch mode {
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }

    private func presetShortLabel(_ preset: AIProviderPreset) -> String {
        switch preset {
        case .ollama: return "Ollama"
        case .openai: return "OpenAI"
        case .deepseek: return "DeepSeek"
        case .custom: return lang.t("自定义", "Custom")
        }
    }

    private func testAIConnection() async {
        isTestingAI = true
        testResultText = nil
        testSucceeded = false
        defer { isTestingAI = false }
        do {
            let reply = try await AICommitService.testConnection(config: store.settings.aiConfig)
            testSucceeded = true
            testResultText = lang.t("连接成功：\(reply.prefix(40))", "Connected: \(reply.prefix(40))")
        } catch {
            testSucceeded = false
            testResultText = lang.t("失败：\(error.localizedDescription)", "Failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Reusable Theme Components

struct SettingsCardHeader: View {
    let title: String
    let icon: String
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(scheme == .dark ? 0.22 : 0.13))
                    .frame(width: 24, height: 24)
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(tint)
            }
            Text(title)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
        }
    }
}

struct SettingsInputRow<Field: View>: View {
    let label: String
    @ViewBuilder let field: Field
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 82, alignment: .leading)

            field
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(GitXTheme.subtleFill(scheme: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(GitXTheme.cardBorder(scheme: scheme), lineWidth: 1)
                }
        }
    }
}

private struct GlassTransparencyRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appLanguage) private var lang
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isGlassUI) private var glass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var adjusting = false

    private var enabled: Bool { glass && !reduceTransparency }

    private var detail: String {
        if !glass {
            return lang.t("在「导航 → 界面样式」切换至 Liquid Glass 新版后可调节。", "Choose Liquid Glass in Navigate → Interface Style to adjust this setting.")
        }
        if reduceTransparency {
            return lang.t("系统已开启「减少透明度」，当前使用不透明背景。", "Reduce Transparency is on in macOS. Backgrounds are currently opaque.")
        }
        return lang.t("调节项目栏、标签和工具栏的透光程度，代码区保持实底。", "Adjust the sidebar, tabs and toolbar. Code stays on a solid background.")
    }

    var body: some View {
        let title = lang.t("玻璃透明度", "Glass Transparency")
        let percent = "\(store.glassTransparency)%"
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(verbatim: percent)
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(enabled ? GlassPalette(scheme: scheme).accent : Color.secondary)
                    .accessibilityHidden(true)
                Spacer()
                Button(lang.t("恢复默认", "Reset to Default")) {
                    store.setGlassTransparency(GlassTransparency.standard)
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
                .disabled(!enabled || store.glassTransparency == GlassTransparency.standard)
            }
            HStack(spacing: 10) {
                Text(lang.t("柔和", "Soft"))
                    .foregroundStyle(.secondary)
                Slider(value: Binding(
                    get: { Double(store.glassTransparency) },
                    set: { store.setGlassTransparency(Int($0.rounded()), preview: adjusting) }
                ), in: 0...Double(GlassTransparency.maximum), step: Double(GlassTransparency.step)) { editing in
                    adjusting = editing
                    if !editing { store.finishGlassTransparencyPreview() }
                }
                .accessibilityLabel(title)
                .accessibilityValue(percent)
                .accessibilityHint(detail)
                .accessibilityIdentifier("glass-transparency")
                .tint(.blue)
                Text(lang.t("通透", "Clear"))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11))
            .disabled(!enabled)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled { finishEditing() }
        }
        .onDisappear { finishEditing() }
    }

    private func finishEditing() {
        adjusting = false
        store.finishGlassTransparencyPreview()
    }
}

// MARK: - Transparent Titlebar & Live Appearance Sync

private final class SettingsWindowAccessorNSView: NSView {
    var onWindowReady: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            onWindowReady?(window)
        }
    }
}

private struct SettingsWindowConfigurator: NSViewRepresentable {
    let themeMode: AppThemeMode

    func makeNSView(context: Context) -> SettingsWindowAccessorNSView {
        let view = SettingsWindowAccessorNSView()
        view.onWindowReady = { window in
            configure(window)
        }
        DispatchQueue.main.async {
            if let window = view.window {
                configure(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: SettingsWindowAccessorNSView, context: Context) {
        nsView.onWindowReady = { window in
            configure(window)
        }
        DispatchQueue.main.async {
            if let window = nsView.window {
                configure(window)
            }
        }
    }

    private func configure(_ window: NSWindow) {
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true

        switch themeMode {
        case .system:
            window.appearance = nil
        case .light:
            window.appearance = NSAppearance(named: .aqua)
        case .dark:
            window.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
