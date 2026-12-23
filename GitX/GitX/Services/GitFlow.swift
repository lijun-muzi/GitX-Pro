import Foundation

enum GitFlowKind: CaseIterable, Sendable {
    case feature, release, hotfix

    func prefix(in config: GitFlowConfiguration) -> String {
        switch self {
        case .feature: config.feature
        case .release: config.release
        case .hotfix: config.hotfix
        }
    }

    func base(in config: GitFlowConfiguration) -> String {
        self == .hotfix ? config.production : config.development
    }
}

/// The preview and the Git commands must use the same targets, including custom prefixes.
struct GitFlowBranch: Equatable, Sendable {
    let name: String
    let kind: GitFlowKind
    let targets: [String]
    let versionTag: String?

    init?(_ name: String, config: GitFlowConfiguration) {
        guard name != config.production, name != config.development else { return nil }
        let matches = GitFlowKind.allCases.filter {
            let prefix = $0.prefix(in: config)
            return !prefix.isEmpty && name.hasPrefix(prefix) && name != prefix
        }
        guard let kind = matches.max(by: { $0.prefix(in: config).count < $1.prefix(in: config).count }) else { return nil }
        self.name = name
        self.kind = kind
        targets = kind == .feature ? [config.development] : [config.production, config.development]
        versionTag = kind == .feature ? nil : config.versionTag + name.dropFirst(kind.prefix(in: config).count)
    }
}

struct GitFlowConfiguration: Equatable, Sendable {
    var production = "master"
    var development = "develop"
    var feature = "feature/"
    var release = "release/"
    var hotfix = "hotfix/"
    var versionTag = ""
    var support = "support/"

    static func defaults(for branches: [GitBranch]) -> Self {
        let local = Set(branches.filter { !$0.isRemote }.map(\.name))
        if !local.contains("master") && (local.contains("main") || branches.contains { $0.name == "origin/main" }) {
            return Self(production: "main")
        }
        return Self()
    }

    fileprivate static let fields: [(String, WritableKeyPath<Self, String>)] = [
        ("gitflow.branch.master", \.production),
        ("gitflow.branch.develop", \.development),
        ("gitflow.prefix.feature", \.feature),
        ("gitflow.prefix.release", \.release),
        ("gitflow.prefix.hotfix", \.hotfix),
        ("gitflow.prefix.versiontag", \.versionTag),
        ("gitflow.prefix.support", \.support)
    ]
}

struct GitFlowError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension GitService {
    static func gitFlowState(at path: String, defaults: GitFlowConfiguration) async throws -> (config: GitFlowConfiguration, initialized: Bool) {
        let args = ["config", "--local", "--null", "--get-regexp", "^gitflow\\.(branch|prefix)\\."]
        let result = try await GitRunner.shared.run(args: args, in: path, allowFailure: true)
        if result.exitCode == 1 { return (defaults, false) }
        guard result.succeeded else {
            throw GitError.commandFailed(args: args, exitCode: result.exitCode, stderr: result.stderr)
        }
        var config = defaults
        var keys = Set<String>()
        for record in result.stdout.split(separator: "\0") {
            let pair = record.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2, let field = GitFlowConfiguration.fields.first(where: { $0.0 == pair[0] }) {
                config[keyPath: field.1] = String(pair[1])
                keys.insert(field.0)
            }
        }
        // Defaults and a lone prefix are not proof of initialization.
        let initialized = keys.contains("gitflow.branch.master") && keys.contains("gitflow.branch.develop")
            && !config.production.isEmpty && !config.development.isEmpty && config.production != config.development
        return (config, initialized)
    }

    static func gitFlowConfiguration(at path: String, defaults: GitFlowConfiguration) async throws -> GitFlowConfiguration {
        try await gitFlowState(at: path, defaults: defaults).config
    }

    static func validateGitFlow(at path: String, config: GitFlowConfiguration) async throws {
        let git = GitRunner.shared
        guard config.production != config.development else {
            throw GitFlowError(message: L10n.t("生产分支和开发分支不能相同。", "Production and development branches must differ."))
        }
        let prefixes = [config.feature, config.release, config.hotfix]
        guard !prefixes.contains(""), Set(prefixes).count == prefixes.count else {
            throw GitFlowError(message: L10n.t("功能、发布和补丁前缀不能为空或重复。", "Feature, release and hotfix prefixes must be nonempty and distinct."))
        }
        for name in [config.production, config.development] + prefixes.map({ $0 + "example" }) {
            let check = try await git.run(args: ["check-ref-format", "--branch", name], in: path, allowFailure: true)
            guard check.succeeded, check.stdout == name + "\n" else {
                throw GitFlowError(message: L10n.t("分支名或分支前缀无效。", "Invalid branch name or prefix."))
            }
        }
        let tag = try await git.run(args: ["check-ref-format", "refs/tags/\(config.versionTag)1.0"], in: path, allowFailure: true)
        guard tag.succeeded, !config.versionTag.hasPrefix("-") else {
            throw GitFlowError(message: L10n.t("版本标签前缀无效。", "Invalid version tag prefix."))
        }

    }

    static func initializeGitFlow(at path: String, config: GitFlowConfiguration) async throws {
        try await validateGitFlow(at: path, config: config)
        let git = GitRunner.shared
        // Resolve exact refs, never an ambiguous short name or a tag. No checkout or fetch.
        func commit(_ ref: String) async throws -> String? {
            let result = try await git.run(args: ["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"], in: path, allowFailure: true)
            return result.succeeded ? result.stdout.trimmingCharacters(in: .newlines) : nil
        }

        guard var base = try await commit("HEAD") else {
            throw GitFlowError(message: L10n.t("请先创建首次提交，再初始化 Git Flow。", "Create an initial commit before initializing Git Flow."))
        }
        var updates = ""
        for name in [config.production, config.development] {
            let ref = "refs/heads/\(name)"
            if let existing = try await commit(ref) {
                base = existing
                updates += "verify \(ref) \(existing)\n"
            } else {
                base = try await commit("refs/remotes/origin/\(name)") ?? base
                updates += "create \(ref) \(base)\n"
            }
        }

        // Stage the complete config under Git's lock. A failed ref transaction leaves it untouched.
        guard let common = resolveGitCommonDirectory(at: path) else { throw GitError.invalidRepository(path) }
        let file = URL(fileURLWithPath: common).appendingPathComponent("config").resolvingSymlinksInPath()
        let lock = file.appendingPathExtension("lock")
        try FileManager.default.copyItem(at: file, to: lock)
        var installed = false
        defer { if !installed { try? FileManager.default.removeItem(at: lock) } }
        for (key, field) in GitFlowConfiguration.fields {
            // An empty versiontag must be stored explicitly for git-flow.
            try await git.run(args: ["config", "--file", lock.path, key, config[keyPath: field]], in: path)
        }
        try await git.run(args: ["update-ref", "--stdin"], in: path, stdinData: Data(updates.utf8))
        guard rename(lock.path, file.path) == 0 else {
            throw GitFlowError(message: L10n.t("已处理分支，但无法保存 Git Flow 配置，请检查仓库权限。", "Branches are ready but Git Flow settings could not be saved. Check repository permissions."))
        }
        installed = true
    }
}
