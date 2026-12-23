# GitX-Pro

<p align="center">
  <strong>A lightweight, modern native macOS Git client built with SwiftUI &amp; AppKit.</strong><br/>
  A fast, low-memory, frosted-glass alternative to Sourcetree.
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS%2015.5%2B-0A84FF?style=flat-square&logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5%20%7C%20SwiftUI%20%2B%20AppKit-F05138?style=flat-square&logo=swift">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-22C55E?style=flat-square">
</p>

<p align="center">
  <strong>English</strong> | <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/images/gitx-ui.jpg" alt="GitX Modern Frosted-Glass macOS Interface" width="100%">
</p>

---

## GitX-Pro v0.1.5

This private fork of [GitX](https://github.com/zcnovice/GitX) adds collapsible branch folders, a resizable sidebar, Git Flow initialization and toolbar tooltips. Double-click the sidebar divider to reset its width.

## New in [v0.1.3](CHANGELOG.md#013---2026-12-23)

### Work on two branches at once

Keep your current edits in place while you review another branch or start a fix in a separate directory.

1. Press `⌥3` and choose **Worktrees → New Worktree**. You can also right-click a branch or a commit in History to use it as the starting point.
2. Choose **New Branch**, **Existing Branch**, or **Detached HEAD**. Pick a destination and select **Open in GitX After Creating** to open the worktree in a new tab.
3. Expand the parent repository in the sidebar to switch between open worktrees. If a branch is already checked out elsewhere, use **Open Worktree** in the branch list.

Right-click a linked worktree to lock, unlock, move, or remove it. **Remove Worktree** deletes its directory and keeps the local branch by default. **Force Remove** can permanently discard uncommitted changes.

### Resolve conflicts in GitX

1. Open **Changes** (`⌥1`) and select a conflicted file. For each text block, choose **Accept Ours**, **Accept Theirs**, **Both** in either order, or **Edit**. With `diff3` markers, you can also inspect the common ancestor.
2. Choose **Save & Mark Resolved** to write and stage the file. For binary or delete/modify conflicts, choose an available file version or delete the file.
3. Once all files are resolved, use the banner to complete the merge or continue the rebase, cherry-pick, or revert. You can also abort the operation from the banner.

> During a rebase, **Ours** refers to the target base (HEAD) and **Theirs** to the commit Git is replaying.

---

## Why GitX?

Existing macOS Git clients like Sourcetree often suffer from dated interfaces and heavy memory consumption when multiple repositories stay open. **GitX** is engineered from the ground up with native SwiftUI, targeted AppKit virtualization, and the system `git` CLI to stay fast, crisp, and effortless.

### 1. Ultra-Low Memory Footprint (~76–100 MB vs. Sourcetree's 1.43 GB)

In side-by-side daily usage, GitX uses roughly **10×–18× less RAM** than Sourcetree (typically ~76 MB to just over 100 MB):

<table>
  <tr>
    <th align="center">GitX (Native SwiftUI + AppKit)</th>
    <th align="center">Sourcetree</th>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/images/memory-gitx.png" alt="GitX Memory Usage: 76 MB" width="400"><br/>
      <strong>76 MB</strong>
    </td>
    <td align="center">
      <img src="docs/images/memory-sourcetree.png" alt="Sourcetree Memory Usage: 1.43 GB" width="400"><br/>
      <strong>1.43 GB</strong>
    </td>
  </tr>
</table>

### 2. Modern Native macOS Interface

GitX replaces cluttered legacy panels and gray system popups with a refined **frosted-glass design system**, ambient canvas accents, seamless Light / Dark / System themes (`⇧⌘D`), custom per-repository icons, native `NSVisualEffectView`-backed **frosted-glass context menus & confirmation sheets**, and an uncluttered workspace layout that feels right at home on modern macOS.

### At a Glance: GitX vs. Sourcetree

| Feature | GitX | Sourcetree |
| :--- | :--- | :--- |
| **Memory Usage** | **~76–100 MB** (measured at 76 MB) | **1.43 GB** in the same workload |
| **UI & Theming** | Modern frosted-glass UI, glass context menus & dialogs, Light/Dark/System themes, custom repo icons | Legacy desktop layout |
| **Changelists & Patches** | IDEA-style file changelists, "Do Not Commit" protection, exclusive group commit, collapsible file tree & Unified Patch export | Staging area only |
| **Multi-Window & Tabs** | Pinned tabs, `⌃Tab` MRU switch, drag-to-tear-off windows, cross-window tab transfer & double-click titlebar zoom | Standard window tabs |
| **Diff Rendering** | AppKit `NSTableView`-virtualized diff view, inline word highlights, fast large-file truncation | Standard diff viewer |
| **Built-in Analytics** | Global & per-repo 53-week Contribution Heatmap, streaks, trends, contributors & hot files | Not built-in |
| **AI Commit Messages** | Built-in support for Ollama (local), OpenAI, DeepSeek & custom compatible APIs | Not built-in |
| **Real-Time Sync** | Smart `FSEvents` classification (worktree vs. `.git` metadata), preserves selection | Basic polling / refresh |
| **Auto-Updates** | Built-in GitHub Releases updater with SHA-256 verification & atomic in-place relaunch | External updater framework |
| **Sourcetree Migration** | One-click import of repositories & folder groups from `browser.plist` | — |
| **Bilingual UI** | Instant runtime switch between English & Simplified Chinese | System-level only |

---

## Core Features

- **One-Click Sourcetree Migration & Organization**: Import existing repositories and folder groups directly from `~/Library/Application Support/SourceTree/browser.plist`, batch-scan folders, clone from URLs, organize with drag-and-drop sidebar groups, assign custom repo icons, and jump anywhere with the `⌘K` Quick Switcher.
- **IDEA-Style Changelists & Patch Workflow**:
  - Group uncommitted files into custom color-coded **Changelists** alongside a dedicated **New / Unversioned** section and optional **Staging Area** mode.
  - Protect local configs or temporary debug files with **Do Not Commit** rules that remember paths and automatically re-group them on future edits.
  - Drag and drop files across changelists, toggle between flat list and **collapsible directory tree** views, and right-click groups, files, directories, or blank space via custom **frosted-glass context menus**.
  - **Exclusive group commit & draft sync**: right-click any changelist to commit only that group, auto-prefilling and preserving per-changelist commit drafts while focusing the composer.
  - Per-group or per-file **rollback**, **shelve/stash**, **open source / reveal in Finder**, and full **Unified Patch** export (`.patch` file or clipboard copy) for both tracked and untracked files.
- **Browser-Grade Multi-Tab & Multi-Window**: Keep active repositories pinned in the top tab bar, bounce between recent projects with `⌃Tab`, step across tabs with `⇧⌘[` / `⇧⌘]`, drag any tab out to tear off a standalone window, drop tabs across windows with live highlight feedback, and **double-click** blank sidebar or tab-bar titlebar areas to smoothly maximize/restore the window.
- **Visual Commit Graph & Full Git Workflow**:
  - Interactive topological multi-branch commit graph with a pinned real-time **Working Copy (WIP)** row.
  - Collapsible Branch / Stash / Tag / Worktree drawer (`⌥⌘B`).
  - File-level and **hunk-level** stage, unstage, and discard with inline word-level diff highlights.
  - Virtualized `NSTableView` diff viewer built for large files, plus fast truncation previews for oversized untracked files.
  - Amend, Cherry-pick, Revert, Reset, Merge, Pull (with optional rebase), Push (with tags / force-with-lease), Fetch (prune), and one-click **Fetch All** (`⇧⌘F`).
- **Smart Real-Time Refresh (`FSEvents`)**: Native macOS `FSEvents` watcher that separates worktree edits from `.git` metadata updates, ignores transient `.lock` / `objects/` churn, automatically syncs external CLI/IDE commits, and preserves your active commit selection.
- **Private updates** use GitHub CLI to check GitX-Pro releases and verify the checksum, bundle identifier, version and code signature before replacing the app and restarting.
- **Contribution Analytics & Insights**: Dedicated Global and per-repository dashboards powered by a single-`Canvas` 53-week Contribution Heatmap, current & longest streaks, 12-week commit trends, contributor breakdowns, and hot-file churn rankings.
- **Built-in AI Commit Assistant**: Optional LLM integration supporting **Ollama (local)**, **OpenAI**, **DeepSeek**, and any custom OpenAI-compatible API endpoint to generate clean Conventional Commits messages straight from your checked changelist files or staged diff.
- **100% Native System `git` Compatibility**: Runs non-sandboxed and delegates Git operations to your system `git` CLI — seamlessly honoring existing SSH keys/agents, GPG signing, `~/.gitconfig`, Git Hooks, and Git LFS.
- **Instant Bilingual UI**: Switch between English and Simplified Chinese on the fly in Settings (`⌘,`) with full persistence.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘K` | Quick Switch Repository |
| `⌃Tab` | Switch to Previous (MRU) Repository |
| `⇧⌘[` / `⇧⌘]` | Previous / Next Open Tab |
| `⇧⌘W` | Close Current Repository Tab |
| `⌘1` / `⌘2` | Global Overview / Statistics |
| `⌥1` / `⌥2` / `⌥3` / `⌥4` | Changes / History / Branches & Stashes / Repository Stats |
| `⌘\` | Toggle Sidebar |
| `⌥⌘B` | Show / Hide Branch Drawer |
| `⇧⌘D` | Toggle Dark / Light Mode |
| `⌘N` | New Window |
| `⇧⌘O` | Add Local Repository |
| `⇧⌘N` | Clone from URL |
| `⌘R` | Refresh All Repositories |
| `⇧⌘F` | Fetch All Repositories |
| `⌘,` | Open Settings |

---

## Requirements & Installation

### System Requirements

- **macOS 15.5** or later
- System `git` installed (pre-installed with Xcode Command Line Tools)
- In-app updates require GitHub CLI. Run `gh auth login` with an account that can read this private repository.

### Install and update

1. Download the ZIP for your Mac from [GitX-Pro Releases](https://github.com/lijun-muzi/GitX-Pro/releases). Quit GitX, unpack the ZIP and move `GitX-Pro.app` to `/Applications`. Existing repositories and settings carry over.
2. **GitX-Pro → Check for Updates…** installs the latest stable release and restarts automatically. Launch checks only notify. Drafts and pre-releases do not trigger installation.

### Automated releases

Each push to `main` queues [Publish GitX-Pro](https://github.com/lijun-muzi/GitX-Pro/actions/workflows/release.yml). The workflow increments the latest stable patch version (e.g. `v0.1.5` → `v0.1.6`), [builds and verifies](scripts/build-pro.sh) the Apple Silicon ZIP, then tags the pushed commit and publishes it as Latest. Version and build numbers go directly into the app bundle without a separate commit or Xcode project edit.

Retry failed builds in Actions. Already released commits are skipped and existing tags are never overwritten. Publishing uses the built-in `GITHUB_TOKEN`. The client still uses your local `gh` login for private downloads.

### Option 2: Build from Source

```bash
gh repo clone lijun-muzi/GitX-Pro
cd GitX-Pro
open GitX/GitX.xcodeproj
```

Select the **GitX** scheme in Xcode and press `⌘R` to build and run.

Or run unit and integration tests from the terminal:

```bash
xcodebuild test -project GitX/GitX.xcodeproj -scheme GitX -destination 'platform=macOS' -only-testing:GitXTests
```

> **Note on App Sandbox**: GitX intentionally disables App Sandbox so it can invoke system `git`, read `~/.ssh` and `~/.gitconfig`, and execute repository Git Hooks without restriction.

---

## Project Structure

```text
GitX/
├── GitX/
│   ├── Assets.xcassets/       # AppIcon and AccentColor
│   ├── DesignSystem/          # Theme, GlassContextMenu, GlassConfirmSheet
│   ├── Models/                # AppSettings, ChangeList, ContributionStats, GitBranch, GitCommit, GitDiff,
│   │                          # GitConflict, GitFileChange, GitWorktree, Repository
│   ├── Services/              # GitRunner, GitService, AppUpdateService, DiffParser, CommitGraphLayout,
│   │                          # DirectoryWatcher, StatsService, AICommitService, SourcetreeImporter,
│   │                          # RepoStorePersistence, RepoIconCache, Localization
│   ├── State/                 # AppStore, WindowSession, RepositoryWorkspaceModel
│   ├── Views/
│   │   ├── Dashboard/         # GlobalDashboardView
│   │   ├── Settings/          # SettingsView
│   │   ├── Sheets/            # ChangeListSheet, UpdateSheet, CloneRepoSheet, QuickSwitcherOverlay,
│   │   │                      # RepoActionSheets, ScanReposSheet, SourcetreeImportSheet, WorktreeSheets
│   │   ├── Sidebar/           # SidebarView
│   │   ├── Stats/             # ContributionHeatmapView, StatsDashboardView
│   │   ├── Workspace/         # ActiveRepoTabBar, BranchesStashesView, ChangesView, DiffView, HistoryView,
│   │   │                      # ConflictResolverView, RepoRefDrawerView, RepositoryWorkspaceView
│   │   ├── MainView.swift
│   │   └── WindowTitlebarInteraction.swift
│   ├── ContentView.swift
│   ├── GitX.entitlements
│   └── GitXApp.swift
├── GitXTests/                 # Unit and integration tests
├── GitXUITests/               # UI tests
└── GitX.xcodeproj
```

---

## Documentation & Contributing

- [Changelog](CHANGELOG.md) — version history and recent improvements.
- [Contributing Guide](CONTRIBUTING.md) — build setup, coding guidelines, and pull request checklist.

## License

This project is licensed under the **MIT License** — Copyright (c) 2026 zcnovice. See the [LICENSE](LICENSE) file for full details.
