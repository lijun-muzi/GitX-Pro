import Darwin
import Foundation

extension MergeReviewSource {
    func save(_ content: Data) async throws {
        try Task.checkCancellation()
        guard content.count <= Self.byteLimit else { throw MergeReviewError.tooLarge }
        let dir = open(git.dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { throw MergeReviewError.changed }
        defer { close(dir) }

        // Keep the lock inode for the entire transaction. Git writes a separate,
        // private copy; a replaced/missing lock must never become our new index.
        let lock = openat(dir, "index.lock", O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw MergeReviewError.locked }
        var owner = stat()
        guard fstat(lock, &owner) == 0 else {
            close(lock)
            throw MergeReviewError.locked
        }
        func ownsLock() -> Bool {
            var now = stat()
            return fstatat(dir, "index.lock", &now, AT_SYMLINK_NOFOLLOW) == 0 &&
                owner.st_dev == now.st_dev && owner.st_ino == now.st_ino
        }
        defer {
            if ownsLock() { unlinkat(dir, "index.lock", 0) }
            close(lock)
        }
        let index = openat(dir, "index", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard index >= 0 else { throw MergeReviewError.changed }
        defer { close(index) }
        var before = stat()
        guard fstat(index, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw MergeReviewError.changed }
        func stillCurrent() -> Bool {
            var now = stat()
            return ownsLock() && fstatat(dir, "index", &now, AT_SYMLINK_NOFOLLOW) == 0 &&
                before.st_dev == now.st_dev && before.st_ino == now.st_ino && before.st_size == now.st_size &&
                before.st_ctimespec.tv_sec == now.st_ctimespec.tv_sec &&
                before.st_ctimespec.tv_nsec == now.st_ctimespec.tv_nsec
        }
        try await verifyOriginal()
        let name = "gitx-merge-index-\(UUID())"
        let alternate = git.dir + "/" + name
        let copy = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard copy >= 0 else { throw MergeReviewError.notSaved }
        defer {
            close(copy)
            unlinkat(dir, name, 0)
        }
        guard stillCurrent(), fcopyfile(index, copy, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_STAT)) == 0 else {
            throw MergeReviewError.changed
        }
        do {
            let blob = try await git.run(["hash-object", "-w", "--path=\(git.path)", "--stdin"], input: content)
            let oid = String(decoding: blob, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard oid.count == stages[2]?.oid.count, oid.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw MergeReviewError.notSaved
            }
            let mode = try await stagedMode()
            guard stillCurrent() else { throw MergeReviewError.changed }
            // --cacheinfo without --add requires an existing entry, even if the
            // alternate disappears. The entire literal name follows the second comma.
            try await git.run(["update-index", "--cacheinfo", "\(mode),\(oid),\(git.path)"], index: alternate)
            let staged = try await git.run(["ls-files", "-s", "-z", "--", git.path], index: alternate)
            guard staged.elementsEqual("\(mode) \(oid) 0\t\(git.path)\0".utf8) else { throw MergeReviewError.notSaved }
        } catch let error as MergeReviewError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw MergeReviewError.notSaved
        }
        // A clean filter or a hook may have run during preparation.
        try await verifyOriginal()
        try install(content, indexDir: dir, prepared: name, stillCurrent: stillCurrent)
    }

    private func verifyOriginal() async throws {
        do {
            guard try await git.stages() == stages, try matchesOriginal() else { throw MergeReviewError.changed }
        } catch {
            try Task.checkCancellation()
            throw MergeReviewError.changed
        }
    }

    /// When the executable bit is unreliable, Git add keeps the mode of stage 2.
    private func stagedMode() async throws -> String {
        let disk = original.mode & S_IXUSR == 0 ? "100644" : "100755"
        guard let ours = stages[2]?.mode, ours != disk else { return disk }
        let value = try await git.run(["config", "--type=bool", "--default=true", "--get", "core.fileMode"])
        return value.elementsEqual("false\n".utf8) ? ours : disk
    }

    private func matchesOriginal() throws -> Bool {
        try git.operation() == operation && MergeReviewFile(repo: git.repo, path: git.path) == original
    }

    private func install(_ content: Data, indexDir: Int32, prepared: String, stillCurrent: () -> Bool) throws {
        let root = open(git.repo, O_DIRECTORY | O_RDONLY | O_CLOEXEC)
        guard root >= 0 else { throw MergeReviewError.changed }
        defer { close(root) }
        let path = git.path as NSString
        let directory = path.deletingLastPathComponent
        let name = path.lastPathComponent
        let parent = openat(root, directory.isEmpty ? "." : directory, O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC)
        guard parent >= 0 else { throw MergeReviewError.changed }
        defer { close(parent) }
        let temp = ".gitx-merge-\(UUID())"
        let fd = openat(parent, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MergeReviewError.notSaved }
        var removeTemp = true
        defer {
            close(fd)
            if removeTemp { unlinkat(parent, temp, 0) }
        }
        do {
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: content)
            guard fchmod(fd, original.mode & 0o777) == 0 else { throw MergeReviewError.notSaved }
        } catch { throw MergeReviewError.notSaved }
        let candidate = try MergeReviewFile(parent: parent, path: temp)
        guard candidate.bytes == content, (try? matchesOriginal()) == true, stillCurrent() else { throw MergeReviewError.changed }
        try Task.checkCancellation()

        // A plain atomic replace can lose edits between the last read and the
        // rename. Swap instead, then verify the displaced inode before committing.
        func swap() -> Bool { renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0 }
        guard swap() else { throw MergeReviewError.notSaved }
        let unchanged = (try? MergeReviewFile(parent: parent, path: temp)) == original &&
            (try? MergeReviewFile(repo: git.repo, path: git.path)) == candidate && (try? git.operation()) == operation
        if unchanged, stillCurrent(), renameat(indexDir, prepared, indexDir, "index") == 0 { return }

        // Never roll back over an editor's newer contents.
        guard (try? MergeReviewFile(parent: parent, path: name)) == candidate, swap() else {
            removeTemp = false
            throw MergeReviewError.interrupted
        }
        throw unchanged ? MergeReviewError.notSaved : MergeReviewError.changed
    }
}
