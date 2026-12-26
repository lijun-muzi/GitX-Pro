import Foundation
import Testing
@testable import GitX

struct SidebarIndexTests {
    @Test func preservesOrderAndKeepsPinnedRepositoriesOutOfGroups() {
        let group = UUID()
        let first = SavedRepository(name: "Z", path: "/demo/z", groupId: group)
        let second = SavedRepository(name: "A", path: "/demo/a", groupId: group)
        let pinned = SavedRepository(name: "P", path: "/demo/p", groupId: group, isPinned: true)
        let loose = SavedRepository(name: "L", path: "/demo/l")
        let child = SavedRepository(name: "C", path: "/demo/c", isPinned: true, parentRepositoryId: first.id)
        let index = SidebarIndex(
            repositories: [child, first, pinned, loose, second],
            summaries: [:], search: "  \n", selection: .dashboard
        )
        #expect(index.pinned == [pinned])
        #expect(index.grouped[group] == [first, second])
        #expect(index.ungrouped == [loose])
        #expect(index.worktrees(for: first.id).visible == [child])
        #expect(!index.worktrees(for: first.id).autoExpand)
    }

    @Test(arguments: [false, true])
    func childMatchesRevealParentAndKeepTotalCount(otherSelected: Bool) {
        let parent = SavedRepository(name: "Root", path: "/demo/root")
        let name = SavedRepository(name: "Fix", path: "/demo/a", parentRepositoryId: parent.id)
        let branch = SavedRepository(name: "B", path: "/demo/b", parentRepositoryId: parent.id)
        let path = SavedRepository(name: "C", path: "/demo/fix", parentRepositoryId: parent.id)
        let other = SavedRepository(name: "D", path: "/demo/d", parentRepositoryId: parent.id)
        let index = SidebarIndex(
            repositories: [name, parent, branch, other, path],
            summaries: [branch.id: RepositoryStatusSummary(currentBranch: "hotfix/demo")],
            search: " FIX\n", selection: otherSelected ? .repository(other.id) : .dashboard
        )
        #expect(index.ungrouped == [parent])
        let children = index.worktrees(for: parent.id)
        #expect(children.autoExpand)
        #expect(children.count == 4)
        #expect(children.visible == [name, branch, path])
    }

    @Test func parentOnlyMatchKeepsAllChildrenAndSelectionIsWindowLocal() {
        let parent = SavedRepository(name: "Root", path: "/demo/primary")
        let child = SavedRepository(name: "Linked", path: "/demo/linked", parentRepositoryId: parent.id)
        func index(_ selection: NavigationDestination) -> SidebarIndex {
            SidebarIndex(repositories: [parent, child], summaries: [:], search: "PRIMARY", selection: selection)
        }
        let selected = index(.repository(child.id))
        let otherWindow = index(.repository(parent.id))
        #expect(selected.ungrouped == [parent])
        #expect(selected.worktrees(for: parent.id).visible == [child])
        #expect(selected.worktrees(for: parent.id).autoExpand)
        #expect(!otherWindow.worktrees(for: parent.id).autoExpand)
    }

    @Test func noResultsKeepsOverviewCountAndDoesNotShowEmptyLibrary() {
        let parent = SavedRepository(name: "Root", path: "/demo/root")
        let child = SavedRepository(name: "Child", path: "/demo/child", parentRepositoryId: parent.id)
        let missing = SavedRepository(name: "Missing", path: "/demo/gone")
        let index = SidebarIndex(
            repositories: [parent, child, missing],
            summaries: [
                parent.id: RepositoryStatusSummary(currentBranch: "topic", stagedCount: 1),
                child.id: RepositoryStatusSummary(unstagedCount: 2),
                missing.id: RepositoryStatusSummary(unstagedCount: 2, isMissing: true)
            ],
            search: "topic", selection: .dashboard
        )
        #expect(index.ungrouped.isEmpty)
        #expect(index.hasTopLevelRepositories)
        #expect(index.dirtyCount == 1)
        let orphan = SidebarIndex(repositories: [child], summaries: [:], search: "", selection: .dashboard)
        #expect(!orphan.hasTopLevelRepositories)
    }
}
