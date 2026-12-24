import Darwin
import Foundation

struct SSHKeyInfo: Identifiable, Sendable {
    let id: String
    let name: String
    let publicKey: String?
    let fingerprint: String?
    let hosts: [String]
    let hasPrivateFile: Bool
    var inAgent: Bool

    var algorithm: String {
        guard let type = publicKey?.split(separator: " ").first else { return "" }
        if type.contains("ed25519") { return "ED25519" }
        if type.contains("ecdsa") { return "ECDSA" }
        return type.replacingOccurrences(of: "ssh-", with: "").uppercased()
    }

    var comment: String? {
        guard let parts = publicKey?.split(maxSplits: 2, whereSeparator: \.isWhitespace),
              parts.count == 3 else { return nil }
        return String(parts[2])
    }
}

struct SSHInventory: Sendable {
    var keys: [SSHKeyInfo] = []
    var agentAvailable = false
}

enum SSHAlgorithm: String, CaseIterable {
    case ed25519 = "Ed25519"
    case rsa = "RSA 4096"

    var filename: String { self == .ed25519 ? "id_ed25519" : "id_rsa" }
}

struct SSHKeyService: Sendable {
    private let directory: URL
    private let runner: GitRunner
    private let hasAgent: Bool
    private var files: FileManager { .default }

    init(home: URL = URL(fileURLWithPath: NSHomeDirectory()),
         agentSocket: String? = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]) {
        directory = home.appendingPathComponent(".ssh", isDirectory: true)
        var env = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        env["SSH_AUTH_SOCK"] = agentSocket
        hasAgent = agentSocket?.isEmpty == false
        runner = GitRunner(environment: env)
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private func regular(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    // Only read explicit public files and the OpenSSH config, never a private key.
    private func text(_ url: URL) -> String? {
        guard regular(url) else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let data = try? handle.read(upToCount: 262145), data.count <= 262144 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // Parse literal references only. Running ssh -G can execute Match exec directives.
    private func configuredHosts() -> [String: [String]] {
        var result: [String: [String]] = [:]
        var hosts = ["*"]
        let home = directory.deletingLastPathComponent().path
        for line in (text(directory.appendingPathComponent("config")) ?? "").split(whereSeparator: \.isNewline) {
            let parts = line.prefix(while: { $0 != "#" }).split(maxSplits: 1, whereSeparator: { $0.isWhitespace || $0 == "=" })
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \t=\"'"))
            switch parts[0].lowercased() {
            case "host": hosts = value.split(whereSeparator: \.isWhitespace).map(String.init)
            case "match": hosts = ["Match"]
            case "identityfile":
                guard !value.isEmpty, value.lowercased() != "none" else { continue }
                let path = value.hasPrefix("~/") ? home + value.dropFirst() : value.replacingOccurrences(of: "%d/", with: home + "/")
                let base = path.hasSuffix(".pub") ? String(path.dropLast(4)) : path
                result[base, default: []].append(contentsOf: hosts)
            default: break
            }
        }
        return result
    }

    private func publicInfo(_ contents: String?) async -> (line: String, fingerprint: String)? {
        guard let line = contents?.trimmingCharacters(in: .whitespacesAndNewlines),
              !line.contains(where: \.isNewline), line.utf8.count <= 16384 else { return nil }
        let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        guard fields.count >= 2, ["ssh-", "ecdsa-", "sk-"].contains(where: { fields[0].hasPrefix($0) }),
              Data(base64Encoded: String(fields[1])) != nil else { return nil }
        let canonical = fields.joined(separator: " ")
        guard let result = try? await runner.run(args: ["-l", "-E", "sha256", "-f", "-"],
                in: directory.deletingLastPathComponent().path, stdinData: Data((canonical + "\n").utf8),
                executableOverride: "/usr/bin/ssh-keygen"),
              let fingerprint = result.stdout.split(separator: " ").dropFirst().first,
              fingerprint.hasPrefix("SHA256:") else { return nil }
        return (canonical, String(fingerprint))
    }

    func inventory() async throws -> SSHInventory {
        var inventory = SSHInventory()
        let hosts = configuredHosts()
        var paths = Set(hosts.keys)
        if exists(directory) {
            for name in try files.contentsOfDirectory(atPath: directory.path) where !name.hasPrefix(".") {
                let url = directory.appendingPathComponent(name)
                if name.hasSuffix(".pub") {
                    paths.insert(url.deletingPathExtension().path)
                } else if name.hasPrefix("id_") && regular(url) {
                    paths.insert(url.path)
                }
            }
        }
        for path in paths.sorted() {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: path)
            let local = path.hasPrefix("/") && url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
            // A literal IdentityFile may point to a subfolder or a separate key directory.
            // Only its .pub companion is inspected. Do not expand arbitrary config tokens.
            let literal = path.hasPrefix("/") && !path.contains("%") && !path.contains("$")
            let info = local || literal ? await publicInfo(text(url.appendingPathExtension("pub"))) : nil
            inventory.keys.append(SSHKeyInfo(id: path, name: local ? url.lastPathComponent : path,
                publicKey: info?.line, fingerprint: info?.fingerprint, hosts: hosts[path] ?? [],
                hasPrivateFile: (local || literal) && regular(url), inAgent: false))
        }
        if hasAgent, let agent = try? await runner.run(args: ["-L"], in: directory.deletingLastPathComponent().path,
                allowFailure: true, executableOverride: "/usr/bin/ssh-add"), agent.exitCode == 0 || agent.exitCode == 1 {
            inventory.agentAvailable = true
            for line in agent.stdout.split(whereSeparator: \.isNewline) {
                guard let info = await publicInfo(String(line)) else { continue }
                let matches = inventory.keys.indices.filter { inventory.keys[$0].fingerprint == info.fingerprint }
                if matches.isEmpty {
                    inventory.keys.append(SSHKeyInfo(id: info.fingerprint, name: "SSH Agent", publicKey: info.line,
                        fingerprint: info.fingerprint, hosts: [], hasPrivateFile: false, inAgent: true))
                } else {
                    for i in matches { inventory.keys[i].inAgent = true }
                }
            }
        }
        return inventory
    }

    func suggestedName(for algorithm: SSHAlgorithm) -> String {
        var name = algorithm.filename
        var suffix = 1
        while exists(directory.appendingPathComponent(name)) || exists(directory.appendingPathComponent(name + ".pub")) {
            suffix += 1
            name = "\(algorithm.filename)_\(suffix)"
        }
        return name
    }

    private var collision: GitSettingsError {
        GitSettingsError(L10n.t("文件已存在，请换一个密钥名称。", "File already exists. Choose another key name."))
    }

    func generate(name: String, algorithm: SSHAlgorithm, comment: String, passphrase: String) async throws -> String {
        guard name.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,95}$"#, options: .regularExpression) != nil,
              !name.lowercased().hasSuffix(".pub"),
              !["config", "known_hosts", "authorized_keys", "environment", "rc"].contains(name.lowercased()),
              comment.rangeOfCharacter(from: .controlCharacters) == nil, comment.utf8.count <= 256 else {
            throw GitSettingsError(L10n.t("请检查密钥名称和注释，名称不能是路径或 SSH 配置文件名。", "Check the name and comment. Paths and SSH config filenames are not allowed."))
        }
        let target = directory.appendingPathComponent(name)
        let pub = target.appendingPathExtension("pub")
        guard !exists(target), !exists(pub) else { throw collision }
        if !exists(directory) {
            try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let stage = try temporaryDirectory()
        defer { try? files.removeItem(at: stage) }
        let key = stage.appendingPathComponent("key")
        let args = algorithm == .ed25519 ? ["-t", "ed25519"] : ["-t", "rsa", "-b", "4096"]
        try await runOpenSSH("/usr/bin/ssh-keygen", args: ["-q", "-f", key.path, "-C", comment] + args,
                             passphrase: passphrase, prompts: 2, stage: stage)
        let publicFile = key.appendingPathExtension("pub")
        guard regular(key), chmod(key.path, 0o600) == 0, await publicInfo(text(publicFile)) != nil else {
            throw GitSettingsError(L10n.t("无法验证新公钥。", "Could not verify the generated public key."))
        }
        if !passphrase.isEmpty {
            // Fail closed if an unavailable askpass helper produced an unprotected key.
            let check = try await runner.run(args: ["-y", "-P", "", "-f", key.path],
                in: stage.path, allowFailure: true, executableOverride: "/usr/bin/ssh-keygen")
            guard !check.succeeded else {
                throw GitSettingsError(L10n.t("密码短语保护未生效，未保存密钥。", "Passphrase protection failed. Key not saved."))
            }
        }
        try Task.checkCancellation()
        // link(2) fails rather than replacing a file or symlink created during generation.
        try install(publicFile, at: pub)
        do { try install(key, at: target) }
        catch {
            try? files.removeItem(at: pub)
            throw error
        }
        return target.path
    }

    private func install(_ source: URL, at target: URL) throws {
        if link(source.path, target.path) != 0 {
            if errno == EEXIST { throw collision }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func addToAgent(_ key: SSHKeyInfo, passphrase: String) async throws {
        let url = URL(fileURLWithPath: key.id)
        let isLocal = directory.appendingPathComponent(url.lastPathComponent).path == key.id
        guard hasAgent, key.hasPrivateFile, key.id == url.path, isLocal || configuredHosts()[key.id] != nil, regular(url) else {
            throw GitSettingsError(L10n.t("SSH 代理或本地密钥不可用。", "SSH agent or local key unavailable."))
        }
        let stage = try temporaryDirectory()
        defer { try? files.removeItem(at: stage) }
        try await runOpenSSH("/usr/bin/ssh-add", args: [url.path], passphrase: passphrase, prompts: 1, stage: stage)
    }

    private func temporaryDirectory() throws -> URL {
        let stage = directory.appendingPathComponent(".git-pro-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return stage
    }

    // OpenSSH prompts via askpass. Passphrases travel only through a private FIFO,
    // never through process arguments, environment variables, logs or regular files.
    private func runOpenSSH(_ executable: String, args: [String], passphrase: String, prompts: Int, stage: URL) async throws {
        guard passphrase.utf8.count <= 512, passphrase.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw GitSettingsError(L10n.t("密码短语不能包含控制字符或超过 512 字节。", "Passphrase must be at most 512 bytes without control characters."))
        }
        let helper = stage.appendingPathComponent("ask")
        let pipe = helper.path + ".pipe"
        let script = """
        #!/bin/sh
        IFS= read -r -t 2 value < "$0.pipe" || exit 1
        printf '%s\\n' "$value"
        """
        guard files.createFile(atPath: helper.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]),
              mkfifo(pipe, 0o600) == 0 else { throw POSIXError(.EACCES) }
        let fd = open(pipe, O_RDWR | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        let bytes = Data(String(repeating: passphrase + "\n", count: prompts).utf8)
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard written == bytes.count else { throw POSIXError(.EIO) }
        let result = try await runner.run(args: args, in: stage.path, allowFailure: true,
            executableOverride: executable, extraEnvironment: ["SSH_ASKPASS_REQUIRE": "force", "SSH_ASKPASS": helper.path])
        if !result.succeeded {
            throw GitSettingsError(prompts == 1
                ? L10n.t("加载失败，请检查密码短语、文件权限和 SSH 代理。", "Could not load key. Check the passphrase, file permissions and SSH agent.")
                : L10n.t("密钥生成失败，请检查 OpenSSH 和目录权限。", "Key generation failed. Check OpenSSH and directory permissions."))
        }
    }
}
