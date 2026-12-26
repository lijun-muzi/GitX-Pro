import Darwin
import Foundation

struct GitCommandResult: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32

    var succeeded: Bool { exitCode == 0 }
}

enum GitError: LocalizedError, Sendable {
    case gitNotFound
    case commandFailed(args: [String], exitCode: Int32, stderr: String)
    case directoryNotFound(String)
    case invalidRepository(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .gitNotFound:
            return L10n.t("未找到系统 git 命令，请先安装 Xcode Command Line Tools。", "System git command not found. Please install Xcode Command Line Tools.")
        case let .commandFailed(args, code, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
            return L10n.t("git \(args.prefix(3).joined(separator: " ")) 执行失败（退出码 \(code)）", "git \(args.prefix(3).joined(separator: " ")) failed (exit code \(code))")
        case let .directoryNotFound(path):
            return L10n.t("目录不存在：\(path)", "Directory does not exist: \(path)")
        case let .invalidRepository(path):
            return L10n.t("不是有效的 Git 仓库：\(path)", "Not a valid Git repository: \(path)")
        case .cancelled:
            return L10n.t("操作已取消", "Operation cancelled")
        }
    }
}

actor GitRunner {
    static let shared = GitRunner()

    private let gitExecutablePath: String?
    private let baseEnvironment: [String: String]

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        self.gitExecutablePath = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }

        var env = environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(existing):\(defaultPath)"
        } else {
            env["PATH"] = defaultPath
        }
        self.baseEnvironment = env
    }

    var gitPath: String? { gitExecutablePath }

    func versionString() async -> String {
        guard let executable = gitExecutablePath else { return L10n.t("未安装", "Not Installed") }
        do {
            let result = try await run(args: ["--version"], in: NSHomeDirectory(), executableOverride: executable)
            return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return L10n.t("未知", "Unknown")
        }
    }

    @discardableResult
    func run(
        args: [String],
        in directory: String,
        stdinData: Data? = nil,
        allowFailure: Bool = false,
        executableOverride: String? = nil,
        extraEnvironment: [String: String] = [:],
        consumeStdout: (@Sendable (FileHandle) throws -> Void)? = nil
    ) async throws -> GitCommandResult {
        guard let executable = executableOverride ?? gitExecutablePath else {
            throw GitError.gitNotFound
        }
        guard FileManager.default.fileExists(atPath: directory) else {
            throw GitError.directoryNotFound(directory)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        if extraEnvironment.isEmpty {
            process.environment = baseEnvironment
        } else {
            var merged = baseEnvironment
            for (k, v) in extraEnvironment {
                merged[k] = v
            }
            process.environment = merged
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe = stdinData != nil ? Pipe() : nil
        if let stdinPipe {
            // Cancelling blame --contents - can close the reader mid-write. Suppress
            // SIGPIPE on this descriptor only, never change the app's signal handlers.
            guard fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            process.standardInput = stdinPipe
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let outBox = DataBox()
                let errBox = DataBox()
                let inputBox = stdinPipe.map { _ in DataBox() }
                let group = DispatchGroup()

                // A short-lived command can exit before its pipe readers are registered.
                group.enter()
                defer { group.leave() }
                process.terminationHandler = { terminatedProcess in
                    // Wait for all pipe workers before reading buffers.
                    group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                        if let error = outBox.error {
                            continuation.resume(throwing: error)
                            return
                        }
                        let stdoutStr = String(data: outBox.data, encoding: .utf8)
                            ?? String(decoding: outBox.data, as: UTF8.self)
                        let stderrStr = String(data: errBox.data, encoding: .utf8)
                            ?? String(decoding: errBox.data, as: UTF8.self)
                        let result = GitCommandResult(
                            stdout: stdoutStr,
                            stderr: stderrStr,
                            exitCode: terminatedProcess.terminationStatus
                        )
                        if !allowFailure && !result.succeeded {
                            continuation.resume(throwing: GitError.commandFailed(
                                args: args,
                                exitCode: result.exitCode,
                                stderr: stderrStr
                            ))
                        } else if result.succeeded, let error = inputBox?.error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume(returning: result)
                        }
                    }
                }

                do {
                    try Task.checkCancellation()
                    try process.run()
                    if Task.isCancelled, process.isRunning { process.terminate() }
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                // Drain stdout and stderr concurrently to avoid 64KB pipe buffer deadlocks.
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { group.leave() }
                    let reader = stdoutPipe.fileHandleForReading
                    if let consumeStdout {
                        do {
                            try consumeStdout(reader)
                        } catch {
                            outBox.error = error
                            try? reader.close()
                            if process.isRunning { process.terminate() }
                        }
                    } else {
                        outBox.data = reader.readDataToEndOfFile()
                    }
                }

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                if let stdinPipe, let stdinData, let inputBox {
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        defer { group.leave() }
                        let writer = stdinPipe.fileHandleForWriting
                        do { try writer.write(contentsOf: stdinData) }
                        catch { inputBox.error = error }
                        try? writer.close()
                    }
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
    var error: Error?
}
