import Darwin
import Foundation

extension MergeReviewSource {
    func save(_ content: Data) async throws {
        try Task.checkCancellation()
        guard forInlineEditor || content.count <= Self.byteLimit else { throw MergeReviewError.tooLarge }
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
        let copy = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard copy >= 0 else { throw MergeReviewError.notSaved }
        defer {
            close(copy)
            unlinkat(dir, name, 0)
        }
        guard stillCurrent(), fcopyfile(index, copy, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_STAT)) == 0 else {
            throw MergeReviewError.changed
        }
        try await install(content, indexDir: dir, prepared: name, stillCurrent: stillCurrent)
    }

    func verifyOriginal() async throws {
        do {
            try await verifyIndex()
            guard try matchesOriginal() else { throw MergeReviewError.changed }
        } catch {
            try Task.checkCancellation()
            throw MergeReviewError.changed
        }
    }

    private func verifyIndex() async throws {
        guard try await git.stages(resolved: resolution != nil) == stages else { throw MergeReviewError.changed }
        if let resolution { try await resolution.merge.verify(git) }
    }

    private func stageWorkingFile(in alternate: String, content: Data) async throws {
        // Stage the installed inode, including its stat data, via the literal path.
        // --cacheinfo leaves zero timestamps, which breaks an immediate merge --abort.
        // --update requires an existing entry and respects the stage-2 mode if
        // core.fileMode is off. A missing private index cannot add a new path.
        // A post-index-change hook must not mutate this private copy behind our back.
        try await git.run(["-c", "core.hooksPath=/dev/null", "add", "--update", "--", git.path], index: alternate)
        if resolution != nil {
            var prepared = try await git.stages(resolved: true, index: alternate)
            let result = prepared.removeValue(forKey: 0)
            guard prepared == stages.filter({ $0.key != 0 }),
                  result != stages[0] || content == original.bytes else { throw MergeReviewError.notSaved }
            return
        }
        let staged = try await git.run(["ls-files", "-s", "-z", "--", git.path], index: alternate)
        guard let tab = staged.firstIndex(of: 9),
              staged[(tab + 1)...].elementsEqual((git.path + "\0").utf8) else { throw MergeReviewError.notSaved }
        let fields = String(decoding: staged[..<tab], as: UTF8.self).split(separator: " ")
        guard fields.count == 3, ["100644", "100755"].contains(fields[0]), fields[2] == "0" else {
            throw MergeReviewError.notSaved
        }
    }

    private func matchesOriginal() throws -> Bool {
        try git.operation() == operation &&
            MergeReviewFile(repo: git.repo, path: git.path, read: .matching(original.bytes)) == original
    }

    private func install(_ content: Data, indexDir: Int32, prepared: String, stillCurrent: () -> Bool) async throws {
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
        let candidate = try MergeReviewFile(parent: parent, path: temp, read: .matching(content))
        guard (try? matchesOriginal()) == true, stillCurrent() else { throw MergeReviewError.changed }
        try Task.checkCancellation()

        // A plain atomic replace can lose edits between the last read and the
        // rename. Swap instead, then verify the displaced inode before committing.
        func swap() -> Bool { renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP)) == 0 }
        guard swap() else { throw MergeReviewError.notSaved }
        func unchanged() -> Bool {
            (try? MergeReviewFile(parent: parent, path: temp, read: .matching(original.bytes))) == original &&
                (try? MergeReviewFile(repo: git.repo, path: git.path, read: .matching(content))) == candidate &&
                (try? git.operation()) == operation && stillCurrent()
        }
        do {
            guard unchanged() else { throw MergeReviewError.changed }
            try await stageWorkingFile(in: git.dir + "/" + prepared, content: content)
            // A clean filter can run arbitrary work. Recheck the original index,
            // its lock, the displaced file and the new working file afterwards.
            try await verifyIndex()
            guard unchanged() else { throw MergeReviewError.changed }
            try Task.checkCancellation()
            guard renameat(indexDir, prepared, indexDir, "index") == 0 else { throw MergeReviewError.notSaved }
        } catch {
            // Never roll back over an editor's newer contents.
            guard (try? MergeReviewFile(parent: parent, path: name, read: .matching(content))) == candidate, swap() else {
                removeTemp = false
                throw MergeReviewError.interrupted
            }
            try Task.checkCancellation()
            throw (error as? MergeReviewError) ?? MergeReviewError.notSaved
        }
    }
}
