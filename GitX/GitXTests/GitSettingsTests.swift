import Foundation
import Testing
@testable import GitX

struct GitSettingsTests {
    private struct Demo {
        let home: URL
        let repo: URL
        let git: GitRunner

        init() async throws {
            // Keep the Unix-domain agent socket path under Darwin's sun_path limit.
            let base = URL(fileURLWithPath: "/private/tmp")
            home = base.appendingPathComponent("gitpro-demo-" + UUID().uuidString)
            repo = home.appendingPathComponent("Demo")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: false)
            git = GitRunner(environment: [
                "HOME": home.path, "GIT_CONFIG_GLOBAL": home.appendingPathComponent(".gitconfig").path,
                "GIT_CONFIG_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "file"
            ])
            try await git.run(args: ["init", "--template=", "-q", "-b", "main"], in: repo.path)
            let remotes = try await git.run(args: ["remote"], in: repo.path)
            let root = try await git.run(args: ["rev-parse", "--show-toplevel"], in: repo.path)
            let actual = URL(fileURLWithPath: root.stdout.trimmingCharacters(in: .newlines))
            try #require(remotes.stdout.isEmpty)
            try #require(actual.resolvingSymlinksInPath().path == repo.resolvingSymlinksInPath().path)
        }

        func clean() { try? FileManager.default.removeItem(at: home) }
    }

    @Test func globalIdentityAndLocalOverride() async throws {
        let demo = try await Demo()
        defer { demo.clean() }
        let config = GlobalGitConfig(runner: demo.git, home: demo.home.path)
        let empty = try await config.load()
        #expect(empty == GlobalGitIdentity())
        let draft = GlobalGitIdentity(name: "  Demo User  ", email: "demo@example.invalid")
        let saved = try await config.save(draft, replacing: empty)
        #expect(saved == draft.trimmed)
        try await demo.git.run(args: ["config", "--local", "user.name", "Local Demo"], in: demo.repo.path)
        let changed = try await config.save(.init(name: "New Global", email: "new@example.invalid"), replacing: saved)
        let author = try await demo.git.run(args: ["var", "GIT_AUTHOR_IDENT"], in: demo.repo.path)
        #expect(author.stdout.hasPrefix("Local Demo <new@example.invalid>"))
        await #expect(throws: GitSettingsError.self) { try await config.save(draft, replacing: saved) }
        await #expect(throws: GitSettingsError.self) { try await config.save(.init(email: "invalid"), replacing: changed) }
        let cleared = try await config.save(empty, replacing: changed)
        #expect(cleared == empty)
        let local = try await demo.git.run(args: ["config", "--local", "user.name"], in: demo.repo.path)
        #expect(local.stdout.trimmingCharacters(in: .newlines) == "Local Demo")
    }

    @Test func publicInventoryAndNoOverwrite() async throws {
        let demo = try await Demo()
        defer { demo.clean() }
        let ssh = SSHKeyService(home: demo.home, agentSocket: nil)
        let dir = demo.home.appendingPathComponent(".ssh")
        let before = try await ssh.inventory()
        #expect(before.keys.isEmpty)
        let path = try await ssh.generate(name: "id_ed25519", algorithm: .ed25519, comment: "demo@example.invalid", passphrase: "")
        #expect(ssh.suggestedName(for: .ed25519) != "id_ed25519")
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let config = "Host demo.invalid\n  IdentityFile ~/.ssh/id_ed25519\nHost alias\n  IdentityFile = \"~/.ssh/custom\"\n"
        try config.write(to: dir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "invalid data".write(to: dir.appendingPathComponent("other.pub"), atomically: true, encoding: .utf8)
        let inventory = try await ssh.inventory()
        let key = try #require(inventory.keys.first { $0.id == path })
        #expect(key.hosts == ["demo.invalid"])
        #expect(key.fingerprint?.hasPrefix("SHA256:") == true)
        #expect(key.publicKey?.hasPrefix("ssh-ed25519 ") == true)
        #expect(key.hasPrivateFile && !key.inAgent)
        #expect(inventory.keys.filter { $0.publicKey != nil }.count == 1)
        #expect(inventory.keys.contains { $0.name == "custom" && $0.hosts == ["alias"] && $0.publicKey == nil })
        for name in ["../escape", "config", "id_ed25519", "other", "name.pub"] {
            await #expect(throws: GitSettingsError.self) {
                try await ssh.generate(name: name, algorithm: .ed25519, comment: "", passphrase: "")
            }
        }
        let after = try await ssh.inventory()
        #expect(after.keys.first { $0.id == path }?.publicKey == key.publicKey)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("other").path))
    }

    @Test func encryptedKeyWithIsolatedAgent() async throws {
        let demo = try await Demo()
        defer { demo.clean() }
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-agent")
        agent.currentDirectoryURL = demo.home
        agent.environment = ["HOME": demo.home.path, "PATH": "/usr/bin:/bin"]
        agent.arguments = ["-D", "-a", "demo.sock"]
        agent.standardOutput = FileHandle.nullDevice
        try agent.run()
        defer { if agent.isRunning { agent.terminate() } }
        let socket = demo.home.appendingPathComponent("demo.sock").path
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: socket) {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(FileManager.default.fileExists(atPath: socket))
        let ssh = SSHKeyService(home: demo.home, agentSocket: socket)
        let phrase = "Demo $ ' \\ passphrase"
        _ = try await ssh.generate(name: "demo", algorithm: .ed25519, comment: "demo", passphrase: phrase)
        let before = try await ssh.inventory()
        try #require(before.agentAvailable)
        let key = try #require(before.keys.first)
        #expect(!key.inAgent)
        await #expect(throws: GitSettingsError.self) { try await ssh.addToAgent(key, passphrase: "wrong") }
        try await ssh.addToAgent(key, passphrase: phrase)
        let after = try await ssh.inventory()
        #expect(after.keys.count == 1 && after.keys.first?.inAgent == true)
        let dir = demo.home.appendingPathComponent(".ssh")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(Set(names) == ["demo", "demo.pub"])

        let moved = demo.home.appendingPathComponent("Demo Key")
        try FileManager.default.moveItem(at: dir.appendingPathComponent("demo"), to: moved)
        let publicOnly = try await SSHKeyService(home: demo.home, agentSocket: nil).inventory()
        #expect(publicOnly.keys.first?.hasPrivateFile == false)
        #expect(publicOnly.keys.first?.publicKey == key.publicKey)
        try FileManager.default.moveItem(at: dir.appendingPathComponent("demo.pub"), to: moved.appendingPathExtension("pub"))
        let agentOnly = try await ssh.inventory()
        #expect(agentOnly.keys.first?.inAgent == true)
        #expect(agentOnly.keys.first?.fingerprint == key.fingerprint)
        try "Host code.invalid\n IdentityFile \"~/Demo Key\"\n".write(to: dir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let configured = try await ssh.inventory()
        #expect(configured.keys.count == 1)
        #expect(configured.keys.first?.hosts == ["code.invalid"])
        #expect(configured.keys.first?.fingerprint == key.fingerprint)
    }
}
