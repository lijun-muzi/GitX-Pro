import Foundation

struct GitBranch: Identifiable, Hashable, Sendable {
    var id: String { "\(isRemote ? "remote" : "local"):\(name)" }
    let name: String
    let shortName: String
    let isRemote: Bool
    let isCurrent: Bool
    let upstream: String?
    let ahead: Int
    let behind: Int
    let lastCommitHash: String
    let lastCommitSubject: String
    let lastCommitDate: Date?
}

struct GitTag: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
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
            for (depth, part) in branch.name.split(separator: "/").enumerated() {
                let path = parent.isEmpty ? String(part) : "\(parent)/\(part)"
                let isLeaf = path == branch.name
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
