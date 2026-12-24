import Foundation

struct GlobalGitIdentity: Equatable, Sendable {
    var name = ""
    var email = ""

    var trimmed: Self {
        Self(name: name.trimmingCharacters(in: .whitespaces),
             email: email.trimmingCharacters(in: .whitespaces))
    }

    var validationError: String? {
        let value = trimmed
        if [value.name, value.email].contains(where: { $0.rangeOfCharacter(from: .controlCharacters) != nil || $0.contains("<") || $0.contains(">") }) {
            return L10n.t("用户名和邮箱不能包含控制字符或尖括号。", "Name and email cannot contain control characters or angle brackets.")
        }
        if !value.email.isEmpty && value.email.range(of: #"^[^\s@]+@[^\s@]+$"#, options: .regularExpression) == nil {
            return L10n.t("请输入有效的邮箱地址。", "Enter a valid email address.")
        }
        return nil
    }
}

struct GitSettingsError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct GlobalGitConfig: Sendable {
    var runner = GitRunner.shared
    var home = NSHomeDirectory()

    private func read(_ key: String) async throws -> String {
        let args = ["config", "--global", "--get", key]
        let result = try await runner.run(args: args, in: home, allowFailure: true)
        if result.exitCode == 1 { return "" }
        guard result.succeeded else {
            throw GitError.commandFailed(args: args, exitCode: result.exitCode, stderr: result.stderr)
        }
        return result.stdout.trimmingCharacters(in: .newlines)
    }

    func load() async throws -> GlobalGitIdentity {
        try await GlobalGitIdentity(name: read("user.name"), email: read("user.email"))
    }

    private func write(_ key: String, _ value: String) async throws {
        let args = value.isEmpty ? ["--unset", key] : ["--", key, value]
        try await runner.run(args: ["config", "--global"] + args, in: home)
    }

    func save(_ draft: GlobalGitIdentity, replacing previous: GlobalGitIdentity) async throws -> GlobalGitIdentity {
        let value = draft.trimmed
        if let error = value.validationError { throw GitSettingsError(error) }
        guard try await load() == previous else {
            throw GitSettingsError(L10n.t("全局配置已在外部更改，请重新载入。", "Git settings changed elsewhere. Reload to continue."))
        }
        let changedName = previous.name != value.name
        if changedName { try await write("user.name", value.name) }
        do {
            if previous.email != value.email { try await write("user.email", value.email) }
        } catch {
            if changedName, (try? await read("user.name")) == value.name {
                try await write("user.name", previous.name)
            }
            throw error
        }
        return try await load()
    }
}
