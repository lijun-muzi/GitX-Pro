import AppKit
import SwiftUI
import Testing
@testable import GitX

@MainActor
struct HistoryRefHoverTests {
    // The test marks the native help regions without moving the system pointer or opening a tooltip.
    private struct MeasuredHelp: ViewModifier {
        let text: String

        func body(content: Content) -> some View {
            content.modifier(HistoryView.DescriptionHelp(text: text))
                .background(Marker(text: text).allowsHitTesting(false))
        }
    }

    private struct Marker: NSViewRepresentable {
        let text: String
        final class Region: NSView { var text = "" }
        func makeNSView(context: Context) -> Region { Region() }
        func updateNSView(_ view: Region, context: Context) { view.text = text }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func badgeHelpIsLocalToThePaddedRefAndFollowsReusedRows(scheme: ColorScheme) throws {
        let remote = "origin/codex/very-long-branch-name-支付-🚀-100%"
        let local = "feature/very-long-local-branch-name"
        let worktree = "codex/very-long-worktree-branch"
        let refs = [
            GitRef(kind: .head, name: "main"),
            GitRef(kind: .remoteBranch, name: remote),
            GitRef(kind: .localBranch, name: local),
            GitRef(kind: .tag, name: "v1.0.0"),
            GitRef(kind: .localBranch, name: worktree)
        ]
        func demo(_ refs: [GitRef]) -> GitCommit {
            GitCommit(hash: String(repeating: "a", count: 40), shortHash: "aaaaaaa", parents: [],
                      authorName: "Demo", authorEmail: "demo@example.invalid", authorDate: .distantPast,
                      subject: "Example commit", body: "Demo details", refs: refs)
        }
        func cell(_ commit: GitCommit, width: CGFloat) -> some View {
            HistoryView.descriptionCell(commit, width: width, scheme: scheme, language: .en, help: MeasuredHelp.init)
                .frame(height: 34)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 34),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: cell(demo(refs), width: 720))
        host.sizingOptions = []
        window.contentView = host

        func markers(_ view: NSView) -> [Marker.Region] {
            if let region = view as? Marker.Region { return [region] }
            return view.subviews.flatMap(markers)
        }
        func check(_ commit: GitCommit, width: CGFloat, expected: [String]) throws {
            host.rootView = cell(commit, width: width)
            window.setContentSize(NSSize(width: width, height: 34))
            host.layoutSubtreeIfNeeded()
            let regions = markers(host).map { ($0.text, $0.convert($0.bounds, to: host)) }
                .sorted { $0.1.minX < $1.1.minX }
            let labels = commit.refs.map { HistoryView.refHelp($0, language: .en) }
            let hidden = labels.dropFirst(expected.count).joined(separator: "\n")
            let description = [labels.joined(separator: "\n"), commit.subject, commit.body]
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
            let badgeLabels = Array(labels.prefix(expected.count))
            #expect(commit.refs.prefix(expected.count).map(\.name) == expected)
            try #require(regions.map { $0.0 } == badgeLabels + (hidden.isEmpty ? [] : [hidden]) + [description])
            for (index, region) in regions.dropLast().enumerated() {
                let (name, rect) = region
                #expect(rect.width > (index < expected.count ? 24 : 8) && rect.width < 155)
                #expect(rect.height >= 15 && rect.height < 34)
                for x in [rect.minX + 1, rect.minX + 9, rect.midX, rect.maxX - 1] {
                    let hit = regions.filter { $0.1.contains(NSPoint(x: x, y: 17)) }
                    #expect(hit.map { $0.0 } == [name])
                }
            }
            let (help, remaining) = try #require(regions.last)
            #expect(remaining.height == 34 && remaining.maxX >= width - 10)
            #expect(help.contains(commit.subject) && help.contains(commit.body))
            #expect(labels.allSatisfy { help.contains($0) })
        }

        try check(demo(refs), width: 720, expected: ["main", remote, local, "v1.0.0"])
        try check(demo(refs), width: 420, expected: ["main", remote])
        try check(demo([refs[4], refs[0]]), width: 420, expected: [worktree, "main"])
        try check(demo([refs[1]]), width: 180, expected: [remote])
        try check(demo([]), width: 180, expected: [])
        try check(demo(refs), width: 720, expected: ["main", remote, local, "v1.0.0"])
        let twins = [GitRef(kind: .remoteBranch, name: "origin/twin"), GitRef(kind: .localBranch, name: "origin/twin")]
        try check(demo(twins), width: 240, expected: ["origin/twin"])
        try check(demo(twins), width: 440, expected: ["origin/twin", "origin/twin"])
    }

    @Test func helpDistinguishesSourcesWithoutChangingNames() {
        let name = "origin/long/feature,蓝"
        let local = GitRef(kind: .localBranch, name: name)
        let remote = GitRef(kind: .remoteBranch, name: name)
        #expect(HistoryView.refHelp(local, language: .en) == "Local branch · \(name)")
        #expect(HistoryView.refHelp(remote, language: .en) == "Remote-tracking branch · \(name)")
        #expect(HistoryView.refHelp(local, language: .zhHans) == "本地分支 · \(name)")
        #expect(HistoryView.refHelp(remote, language: .zhHans) == "远程跟踪分支 · \(name)")
        #expect(local.name == remote.name && local.id != remote.id)
    }
}
