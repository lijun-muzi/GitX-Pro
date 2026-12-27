import Foundation
import Testing
@testable import GitX

struct RefSafetyTests {
    @Test(arguments: [true, false])
    func branchListsKeepRealHEADNamesAndExcludeDefaultAliases(warnAmbiguous: Bool) async throws {
        try await withDemo { demo in
            try await demo.git("config", "core.warnAmbiguousRefs", warnAmbiguous ? "true" : "false")
            try await demo.git("switch", "-c", "team/HEAD")
            try await demo.git("branch", "team/HEAD2")
            try await demo.git("branch", "origin/peer/HEAD")
            try await demo.git("branch", "origin/trunk")
            try await demo.git("tag", "team/HEAD")
            for remote in ["origin/trunk", "origin/peer/HEAD", "backup/HEAD", "backup/trunk"] {
                try await demo.git("update-ref", "refs/remotes/\(remote)", "HEAD")
            }
            try await demo.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
            let branches = try await GitService.branches(at: demo.path, runner: demo.runner)
            #expect(branches.first?.shortName == "team/HEAD")
            #expect(branches.filter(\.isCurrent).map(\.shortName) == ["team/HEAD"])
            #expect(Set(branches.map(\.id)).count == branches.count)
            let all = RefDrawerResults(query: "", branches: branches, worktrees: [], stashes: [], tags: [])
            #expect(Set(all.local.map(\.shortName)) == ["main", "team/HEAD", "team/HEAD2", "origin/peer/HEAD", "origin/trunk"])
            #expect(Set(all.remote.map(\.shortName)) == ["origin/trunk", "origin/peer/HEAD", "backup/HEAD", "backup/trunk"])
            let matches = RefDrawerResults(query: "peer/HEAD", branches: branches, worktrees: [], stashes: [], tags: [])
            #expect(matches.local.map(\.shortName) == ["origin/peer/HEAD"])
            #expect(matches.remote.map(\.shortName) == ["origin/peer/HEAD"])
            let rows = BranchTreeRow.visibleRows(all.remote, expanded: ["origin", "origin/peer", "backup"])
            #expect(rows.filter { $0.title == "HEAD" }.map(\.path) == ["backup/HEAD", "origin/peer/HEAD"])
        }
    }

    @Test(arguments: ["release", "tags/release", "refs/tags/release"])
    func tagOperationsUseExactRefAndUnpeeledObject(name: String) async throws {
        try await withDemo { demo in
            try await demo.git("branch", "release")
            try await demo.git("tag", "-a", "extra", "-m", "Do not follow")
            try await demo.git("config", "push.followTags", "true")
            try await demo.git("commit", "--allow-empty", "-m", "Demo release")
            try await GitService.createTag(at: demo.path, name: "release", message: "Demo", runner: demo.runner)
            try await GitService.createTag(at: demo.path, name: "tags/release", runner: demo.runner)
            try await demo.git("tag", "-a", "refs/tags/release", "-m", "Nested")
            let tags = try await GitService.tags(at: demo.path, runner: demo.runner)
            #expect(Set(tags.map(\.name)) == ["release", "tags/release", "refs/tags/release", "extra"])
            #expect(Set(tags.map(\.id)).count == 4)
            let tag = try #require(tags.first { $0.name == name })
            #expect(tag.fullRef == "refs/tags/\(name)")
            let object = try await demo.git("show-ref", "--verify", "--hash", "--", tag.fullRef)
            #expect(tag.objectID == object && object.hasPrefix(tag.targetHash))
            if name != "tags/release" {
                #expect(try await demo.git("cat-file", "-t", object) == "tag")
                #expect(try await demo.git("rev-parse", "HEAD") != object)
            }
            // Git can resolve a raw hex push source to an identically named branch.
            try await demo.git("update-ref", "refs/heads/\(object)", "HEAD~")
            let before = try await demo.refs()
            try await GitService.pushTag(at: demo.path, tag: tag, runner: demo.runner)
            try await GitService.pushTag(at: demo.path, tag: tag, runner: demo.runner)
            #expect(try await demo.refs(remote: true) == ["\(tag.fullRef) \(object)"])
            #expect(try await demo.refs() == before)
            try await GitService.deleteTag(at: demo.path, tag: tag, runner: demo.runner)
            #expect(try await demo.refs() == before.subtracting(["\(tag.fullRef) \(object)"]))
            #expect(try await demo.refs(remote: true) == ["\(tag.fullRef) \(object)"])
        }
    }

    @Test func replacedAnnotationMissingAndSymbolicRefsAreRejected() async throws {
        try await withDemo { demo in
            try await demo.git("tag", "-a", "v1", "-m", "Old")
            let tag = try await demo.tag("v1")
            try await demo.git("tag", "-fa", "v1", "-m", "Replacement on the same commit")
            let replacement = try await demo.tag("v1")
            #expect(replacement.objectID != tag.objectID)
            try await demo.expectRejected(tag)
            try await demo.git("tag", "-d", "v1")
            try await demo.expectRejected(replacement)
            try await demo.git("tag", "v1")
            let direct = try await demo.tag("v1")
            for (ref, oid) in [("refs/heads/main", direct.objectID), ("refs/tags/v1\0x", direct.objectID),
                               (direct.fullRef, direct.targetHash), (direct.fullRef, "")] {
                try await demo.expectRejected(GitTag(fullRef: ref, objectID: oid, targetHash: direct.targetHash,
                                                     message: "", date: nil))
            }
            try await demo.git("symbolic-ref", "refs/tags/v1", "refs/heads/main")
            try await demo.expectRejected(direct)
            #expect(try await demo.git("symbolic-ref", "refs/tags/v1") == "refs/heads/main")
        }
    }

    @Test func invalidCreationNeverInterpretsOptionsOrReplacesTags() async throws {
        try await withDemo { demo in
            try await demo.git("tag", "keep")
            try await demo.git("commit", "--allow-empty", "-m", "Demo next")
            let before = try await demo.refs()
            for name in ["-d", "-f", "--delete", "--list", "", "bad..name", "invalid name", "bad\0name"] {
                await #expect(throws: GitError.self) {
                    try await GitService.createTag(at: demo.path, name: name, target: "keep", runner: demo.runner)
                }
            }
            await #expect(throws: GitError.self) {
                try await GitService.createTag(at: demo.path, name: "keep", target: "-f", runner: demo.runner)
            }
            #expect(try await demo.refs() == before)
            try await demo.git("update-ref", "refs/tags/--delete", "HEAD")
            let tag = try await demo.tag("--delete")
            try await GitService.pushTag(at: demo.path, tag: tag, runner: demo.runner)
            try await GitService.deleteTag(at: demo.path, tag: tag, runner: demo.runner)
            #expect(try await demo.refs() == before)
            #expect(try await demo.refs(remote: true) == ["\(tag.fullRef) \(tag.objectID)"])
        }
    }

    @Test(arguments: ["refs/tags/release", "refs/tags/refs/tags/release", "refs/heads/refs/tags/release"])
    func pushCannotReplaceAnotherRemoteRef(destination: String) async throws {
        try await withDemo { demo in
            try await demo.git("push", "origin", "HEAD:\(destination)")
            let remote = try await demo.refs(remote: true)
            if destination != "refs/tags/release" {
                try await demo.git("tag", "release")
                let sameObject = try await demo.tag("release")
                await #expect(throws: GitError.self) {
                    try await GitService.pushTag(at: demo.path, tag: sameObject, runner: demo.runner)
                }
            }
            try await demo.git("commit", "--allow-empty", "-m", "Demo fast-forward")
            try await demo.git("tag", "-f", "release")
            let tag = try await demo.tag("release")
            await #expect(throws: GitError.self) {
                try await GitService.pushTag(at: demo.path, tag: tag, runner: demo.runner)
            }
            #expect(try await demo.refs(remote: true) == remote)
        }
    }

    @Test(arguments: [true, false])
    func detachedMenuUsesSelectedTagCommitAndRejectsStaleSelection(annotated: Bool) async throws {
        try await withDemo { demo in
            try await demo.git("branch", "release")
            try await demo.git("tag", "release")
            try await demo.git("commit", "--allow-empty", "-m", "Selected commit")
            let expected = try await demo.git("rev-parse", "HEAD")
            try await GitService.createTag(at: demo.path, name: "tags/release",
                                           message: annotated ? "Nested" : nil, runner: demo.runner)
            try await demo.git("commit", "--allow-empty", "-m", "Later commit")
            try await demo.git("tag", "refs/tags/release")
            let tag = try await demo.tag("tags/release")
            var point = CreateWorktreeSheet.DetachedPoint.tag(tag)
            #expect(point.text == "tags/release")
            #expect(point.branchMode == .detachedTag(tag))
            let home = URL(fileURLWithPath: demo.path).deletingLastPathComponent()
            let checkout = home.appendingPathComponent("checkout").path
            let stale = home.appendingPathComponent("stale").path
            try #require(!FileManager.default.fileExists(atPath: checkout) && !FileManager.default.fileExists(atPath: stale))
            let before = try await demo.refs()
            try await GitService.addWorktree(at: demo.path, destinationPath: checkout, mode: point.branchMode,
                                             runner: demo.runner)
            let top = try await demo.git("-C", checkout, "rev-parse", "--show-toplevel")
            try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == checkout)
            #expect(try await demo.git("-C", checkout, "rev-parse", "HEAD") == expected)
            #expect(try await demo.git("-C", checkout, "branch", "--show-current").isEmpty)
            #expect(try await demo.refs() == before)

            try await demo.git("tag", "-f", "tags/release", "HEAD")
            let selection = point.branchMode
            await #expect(throws: GitError.self) {
                try await GitService.addWorktree(at: demo.path, destinationPath: stale, mode: selection,
                                                 runner: demo.runner)
            }
            #expect(!FileManager.default.fileExists(atPath: stale))
            point.text = " HEAD "
            #expect(point.branchMode == .detachedHead(startPoint: "HEAD"))
        }
    }

    private struct Demo {
        let path: String
        let remotePath: String
        let runner: GitRunner

        @discardableResult
        func git(_ args: String...) async throws -> String {
            try await runner.run(args: args, in: path).stdout.trimmingCharacters(in: .newlines)
        }

        func refs(remote: Bool = false) async throws -> Set<String> {
            let result = try await runner.run(args: ["for-each-ref", "--format=%(refname) %(objectname)"],
                                              in: remote ? remotePath : path)
            return Set(result.stdout.split(separator: "\n").map(String.init))
        }

        func tag(_ name: String) async throws -> GitTag {
            let tags = try await GitService.tags(at: path, runner: runner)
            return try #require(tags.first { $0.name == name })
        }

        func expectRejected(_ tag: GitTag) async throws {
            let before = try await refs()
            await #expect(throws: GitError.self) {
                try await GitService.deleteTag(at: path, tag: tag, runner: runner)
            }
            await #expect(throws: GitError.self) {
                try await GitService.pushTag(at: path, tag: tag, runner: runner)
            }
            #expect(try await refs() == before)
            #expect(try await refs(remote: true).isEmpty)
        }
    }

    private func withDemo(_ body: (Demo) async throws -> Void) async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("GitX Refs Demo \(UUID())")
        let root = home.appendingPathComponent("repo")
        let remote = home.appendingPathComponent("origin.git")
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        for directory in [root, remote] {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try #require(directory.resolvingSymlinksInPath().path == directory.path)
        }
        let runner = GitRunner(environment: [
            "HOME": home.path, "TMPDIR": home.path, "XDG_CONFIG_HOME": home.path, "GIT_CEILING_DIRECTORIES": home.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1",
            "GIT_ALLOW_PROTOCOL": "file", "GIT_SSH_COMMAND": "/usr/bin/false",
            "GIT_AUTHOR_NAME": "Demo", "GIT_COMMITTER_NAME": "Demo",
            "GIT_AUTHOR_EMAIL": "demo@example.invalid", "GIT_COMMITTER_EMAIL": "demo@example.invalid"
        ])
        let demo = Demo(path: root.path, remotePath: remote.path, runner: runner)
        try await demo.git("init", "--template=", "-b", "main", ".")
        let top = try await demo.git("rev-parse", "--show-toplevel")
        try #require(URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.path)
        try #require(try await demo.git("remote").isEmpty)
        try await demo.git("init", "--template=", "--bare", "-b", "main", remote.path)
        let bare = try await demo.git("--git-dir=\(remote.path)", "rev-parse", "--absolute-git-dir")
        try #require(URL(fileURLWithPath: bare).resolvingSymlinksInPath().path == remote.path)
        try await demo.git("remote", "add", "origin", remote.path)
        try #require(try await demo.git("remote", "get-url", "--push", "--all", "origin") == remote.path)
        try await demo.git("commit", "--allow-empty", "-m", "Demo initial")
        try await body(demo)
    }
}
