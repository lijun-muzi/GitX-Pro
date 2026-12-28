import Foundation

struct GitBranch: Identifiable, Hashable, Sendable {
    var id: String { "\(isRemote ? "remote" : "local"):\(shortName)" }
    /// Git's revision spelling for commands that need disambiguation.
    let name: String
    /// Exact list and checkout name relative to refs/heads/ or refs/remotes/.
    let shortName: String
    let isRemote: Bool
    let isCurrent: Bool
    let upstream: String?
    let ahead: Int
    let behind: Int
    let lastCommitHash: String
    let lastCommitSubject: String
    let lastCommitDate: Date?
    /// Full tip for validating mutations. A display-only row cannot authorize a rename.
    private(set) var objectID: String = ""
}

struct GitTag: Identifiable, Hashable, Sendable {
    static let prefix = "refs/tags/"
    var id: String { fullRef }
    var name: String { String(decoding: fullRef.utf8.dropFirst(Self.prefix.utf8.count), as: UTF8.self) }
    let fullRef: String
    /// The exact ref value. An annotated tag points to its tag object, not the peeled commit.
    let objectID: String
    let targetHash: String
    let message: String
    let date: Date?
}

struct GitStash: Identifiable, Hashable, Sendable {
    var id: String { ref }
    let index: Int
    let ref: String
    let message: String
    let date: Date?
}

struct GitRemote: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let fetchURL: String
    let pushURL: String
}

/// A visible row in one ref namespace. Keep the full branch for checkout and context actions.
struct BranchTreeRow: Identifiable {
    let path: String
    let title: String
    let depth: Int
    let branch: GitBranch?

    var id: String { branch?.id ?? "folder:\(path)" }

    static func ancestors(of name: String) -> [String] {
        name.indices.filter { name[$0] == "/" }.map { String(name[..<$0]) }
    }

    static func visibleRows(_ branches: [GitBranch], expanded: Set<String>) -> [Self] {
        // Keep GitService's current-first order, even when siblings are not contiguous.
        var children: [String: [Self]] = [:]
        var folders = Set<String>()
        for branch in branches {
            var parent = ""
            for (depth, part) in branch.shortName.split(separator: "/").enumerated() {
                let path = parent.isEmpty ? String(part) : "\(parent)/\(part)"
                let isLeaf = path == branch.shortName
                if isLeaf || folders.insert(path).inserted {
                    children[parent, default: []].append(Self(
                        path: path, title: String(part), depth: depth, branch: isLeaf ? branch : nil
                    ))
                }
                guard !isLeaf && expanded.contains(path) else { break }
                parent = path
            }
        }

        var result: [Self] = []
        func appendChildren(of path: String) {
            for row in children[path] ?? [] {
                result.append(row)
                if row.branch == nil { appendChildren(of: row.path) }
            }
        }
        appendChildren(of: "")
        return result
    }
}

/// Filter original refs, retaining their full names and action targets.
struct RefDrawerResults {
    let local: [GitBranch]
    let remote: [GitBranch]
    let worktrees: [GitWorktree]
    let stashes: [GitStash]
    let tags: [GitTag]

    var isEmpty: Bool {
        local.isEmpty && remote.isEmpty && worktrees.isEmpty && stashes.isEmpty && tags.isEmpty
    }

    init(query: String, branches: [GitBranch], worktrees: [GitWorktree], stashes: [GitStash], tags: [GitTag]) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ value: String) -> Bool { term.isEmpty || value.localizedCaseInsensitiveContains(term) }
        var local: [GitBranch] = []
        var remote: [GitBranch] = []
        for branch in branches where matches(branch.shortName) {
            if branch.isRemote { remote.append(branch) } else { local.append(branch) }
        }
        self.local = local
        self.remote = remote
        self.worktrees = term.isEmpty ? worktrees : worktrees.filter { matches($0.branch ?? "") || matches($0.path) || matches($0.headHash) }
        self.stashes = term.isEmpty ? stashes : stashes.filter { matches($0.ref) || matches($0.message) }
        self.tags = term.isEmpty ? tags : tags.filter { matches($0.name) }
    }
}
