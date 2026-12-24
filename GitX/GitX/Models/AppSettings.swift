import Foundation
import SwiftUI

enum AppThemeMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    var id: String { rawValue }

    var label: String {
        label(in: L10n.current)
    }

    func label(in lang: AppLanguage) -> String {
        switch self {
        case .system: return lang.t("跟随系统", "System")
        case .light: return lang.t("浅色", "Light")
        case .dark: return lang.t("深色", "Dark")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppBackgroundStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard, softGradient

    var id: String { rawValue }

    func label(in lang: AppLanguage) -> String {
        switch self {
        case .standard: return lang.t("默认", "Default")
        case .softGradient: return lang.t("柔和渐变", "Soft Gradient")
        }
    }
}

enum AIProviderPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case ollama = "ollama"
    case openai = "openai"
    case deepseek = "deepseek"
    case custom = "custom"

    var id: String { rawValue }

    var label: String {
        label(in: L10n.current)
    }

    func label(in lang: AppLanguage) -> String {
        switch self {
        case .ollama: return lang.t("Ollama 本地", "Ollama Local")
        case .openai: return lang.t("OpenAI", "OpenAI")
        case .deepseek: return lang.t("DeepSeek", "DeepSeek")
        case .custom: return lang.t("自定义兼容接口", "Custom Compatible API")
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .ollama: return "http://localhost:11434/v1"
        case .openai: return "https://api.openai.com/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .custom: return "http://localhost:11434/v1"
        }
    }

    var defaultModel: String {
        switch self {
        case .ollama: return "qwen2.5-coder:7b"
        case .openai: return "gpt-4o-mini"
        case .deepseek: return "deepseek-chat"
        case .custom: return "qwen2.5-coder:7b"
        }
    }
}

struct AIConfig: Codable, Equatable, Sendable {
    var isEnabled: Bool = false
    var preset: AIProviderPreset = .ollama
    var baseURL: String = AIProviderPreset.ollama.defaultBaseURL
    var apiKey: String = ""
    var model: String = AIProviderPreset.ollama.defaultModel
    var systemPrompt: String = AIConfig.defaultSystemPrompt

    static let defaultSystemPrompt = """
    你是一个专业的 Git 提交信息助手。请根据给定的 git diff 生成一条简洁、规范的 Conventional Commits 提交信息。
    要求：
    1. 第一行格式为 `<type>(<scope>): <简明中文描述>`（如 feat(ui): 优化仓库卡片状态徽标）。
    2. 总长度控制在 60 字以内，不要包含 Markdown 代码块、引号或多余解释。
    3. 如改动涉及多个重要点，可空一行后用 `- ` 列出最多 3 条要点。
    """
}

enum InterfaceStyle: String, Codable, Sendable {
    case classic, glass
}

/// Percentage of the backdrop visible through the navigation surfaces.
enum GlassTransparency {
    static let standard = 40
    static let maximum = 75
    static let step = 5

    static func normalized(_ value: Int) -> Int {
        let bounded = min(maximum, max(0, value))
        return (bounded + step / 2) / step * step
    }

    static func fraction(_ value: Int, style: InterfaceStyle, reduceTransparency: Bool) -> Double {
        guard style == .glass, !reduceTransparency else { return 0 }
        return Double(normalized(value)) / 100
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    var interfaceStyle: InterfaceStyle = .glass
    var glassTransparency: Int
    var themeMode: AppThemeMode = .system
    var backgroundStyle: AppBackgroundStyle = .standard
    var aiConfig: AIConfig = AIConfig()
    var showCompactDashboard: Bool = false
    var autoRefreshEnabled: Bool = true
    var autoCheckUpdates: Bool = true
    var skippedUpdateVersion: String? = nil
    var language: AppLanguage = .zhHans
    var changesViewMode: ChangesViewMode = .changelists
    var useChangesTreeView: Bool = false

    init(
        interfaceStyle: InterfaceStyle = .glass,
        glassTransparency: Int = GlassTransparency.standard,
        themeMode: AppThemeMode = .system,
        backgroundStyle: AppBackgroundStyle = .standard,
        aiConfig: AIConfig = AIConfig(),
        showCompactDashboard: Bool = false,
        autoRefreshEnabled: Bool = true,
        autoCheckUpdates: Bool = true,
        skippedUpdateVersion: String? = nil,
        language: AppLanguage = .zhHans,
        changesViewMode: ChangesViewMode = .changelists,
        useChangesTreeView: Bool = false
    ) {
        self.interfaceStyle = interfaceStyle
        self.glassTransparency = GlassTransparency.normalized(glassTransparency)
        self.themeMode = themeMode
        self.backgroundStyle = backgroundStyle
        self.aiConfig = aiConfig
        self.showCompactDashboard = showCompactDashboard
        self.autoRefreshEnabled = autoRefreshEnabled
        self.autoCheckUpdates = autoCheckUpdates
        self.skippedUpdateVersion = skippedUpdateVersion
        self.language = language
        self.changesViewMode = changesViewMode
        self.useChangesTreeView = useChangesTreeView
    }

    private enum CodingKeys: String, CodingKey {
        case interfaceStyle, glassTransparency, themeMode, backgroundStyle
        case aiConfig
        case showCompactDashboard
        case autoRefreshEnabled
        case autoCheckUpdates
        case skippedUpdateVersion
        case language
        case changesViewMode
        case useChangesTreeView
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Existing installations predate the style preference.
        interfaceStyle = (try? container.decode(InterfaceStyle.self, forKey: .interfaceStyle)) ?? .classic
        let transparency = try? container.decode(Int.self, forKey: .glassTransparency)
        glassTransparency = GlassTransparency.normalized(transparency ?? GlassTransparency.standard)
        self.themeMode = try container.decodeIfPresent(AppThemeMode.self, forKey: .themeMode) ?? .system
        backgroundStyle = (try? container.decode(AppBackgroundStyle.self, forKey: .backgroundStyle)) ?? .standard
        self.aiConfig = try container.decodeIfPresent(AIConfig.self, forKey: .aiConfig) ?? AIConfig()
        self.showCompactDashboard = try container.decodeIfPresent(Bool.self, forKey: .showCompactDashboard) ?? false
        self.autoRefreshEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoRefreshEnabled) ?? true
        self.autoCheckUpdates = try container.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        self.skippedUpdateVersion = try container.decodeIfPresent(String.self, forKey: .skippedUpdateVersion)
        self.language = try container.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .zhHans
        self.changesViewMode = try container.decodeIfPresent(ChangesViewMode.self, forKey: .changesViewMode) ?? .changelists
        self.useChangesTreeView = try container.decodeIfPresent(Bool.self, forKey: .useChangesTreeView) ?? false
    }
}
