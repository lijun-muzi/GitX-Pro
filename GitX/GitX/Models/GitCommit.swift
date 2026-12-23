import Foundation

enum GitRefKind: String, Hashable, Sendable {
    case head
    case localBranch
    case remoteBranch
    case tag
}

struct GitRef: Identifiable, Hashable, Sendable {
    var id: String { "\(kind.rawValue):\(name)" }
    let kind: GitRefKind
    let name: String
}

struct GitCommit: Identifiable, Hashable, Sendable {
    var id: String { hash }
    let hash: String
    let shortHash: String
    let parents: [String]
    let authorName: String
    let authorEmail: String
    let authorDate: Date
    let subject: String
    let body: String
    let refs: [GitRef]

    var isMerge: Bool { parents.count > 1 }

    var descriptionHelp: String {
        [refs.map(\.name).joined(separator: "\n"), subject, body]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func matchesHistory(_ term: String, language: AppLanguage) -> Bool {
        func matches(_ field: String) -> Bool { field.localizedCaseInsensitiveContains(term) }
        if term.isEmpty || matches(hash) || matches(subject) || matches(body)
            || matches(authorName) || matches(authorEmail) || refs.contains(where: { matches($0.name) }) {
            return true
        }
        // Avoid formatting dates for every commit during an ordinary text search.
        if term.allSatisfy({ $0.isNumber || "-: /".contains($0) }) {
            let date = DateDisplay.compactDateTimeString(from: authorDate, language: language)
            if date.contains(term.replacingOccurrences(of: "/", with: "-")) { return true }
        }
        return matches(DateDisplay.relativeString(from: authorDate, language: language))
    }
}

struct CommitFileStat: Identifiable, Hashable, Sendable {
    var id: String { "\(status):\(path)" }
    let path: String
    let oldPath: String?
    let status: String
    let additions: Int
    let deletions: Int

    var fileName: String {
        (path as NSString).lastPathComponent
    }
}
