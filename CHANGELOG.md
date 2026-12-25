# GitX-Pro changelog

See [GitHub Releases](https://github.com/lijun-muzi/GitX-Pro/releases) for each build, its commit, and the current Apple Silicon ZIP. [Installation and update instructions](README.md#install-and-update) apply to GitX-Pro.

## [0.1.36](https://github.com/lijun-muzi/GitX-Pro/releases/tag/v0.1.36) — 2026-12-25

- The default light background is solid white at every glass transparency level. The optional soft gradient and dark appearance remain available.

## [0.1.35](https://github.com/lijun-muzi/GitX-Pro/releases/tag/v0.1.35) — 2026-12-25

- Each window reuses up to four recently visited workspaces. The tab highlight follows changes in label width and settles after a long jump without lifting again.

## Earlier GitX-Pro releases

| Releases | Highlights |
| --- | --- |
| [0.1.28–0.1.34](https://github.com/lijun-muzi/GitX-Pro/compare/v0.1.27...v0.1.34) | Unified the Liquid Glass interface, refined lens motion and refraction, and fixed sidebar button visibility, refresh animation, and update progress. |
| [0.1.23–0.1.27](https://github.com/lijun-muzi/GitX-Pro/compare/v0.1.22...v0.1.27) | Added expandable diff context, mouse-wheel tab scrolling, remote tracking branch checkout, branch deletion scope, glass transparency, background choice, and separate author and email filters. |
| [0.1.16–0.1.22](https://github.com/lijun-muzi/GitX-Pro/compare/v0.1.15...v0.1.22) | Introduced Liquid Glass, Git identity and SSH key management, and fixes for renamed files, non-ASCII paths, and worktree locks. |
| [0.1.6–0.1.15](https://github.com/lijun-muzi/GitX-Pro/compare/v0.1.5...v0.1.15) | Automated releases, added multi-field commit search and adjustable history columns, and extended Git Flow to start and finish branches. |

## [0.1.5](https://github.com/lijun-muzi/GitX-Pro/releases/tag/v0.1.5) — 2026-12-23

- Started GitX-Pro from GitX v0.1.4 with a resizable branch tree, Git Flow initialization, toolbar hints, and updates from this repository via GitHub CLI.

---

# Upstream GitX history

The entries below are preserved from [zcnovice/GitX](https://github.com/zcnovice/GitX). Their DMG, Intel, and upgrade notes describe historical GitX builds. For GitX-Pro, use the [current release](https://github.com/lijun-muzi/GitX-Pro/releases/latest).

## [0.1.4] - 2026-12-23

### Changed

- The update window now renders Markdown headings, lists, links, quotes, and code blocks. It also hides duplicate version titles and gives release notes more room.

### Fixed

- GitX now dismisses the update sheet before quitting and cancels installation if the running app fails to exit.
- When upgrading directly from v0.1.2 or v0.1.3, GitX waits for a lingering copy to quit before opening the workspace. If the old window is stuck, the new window offers a recovery option.

### Upgrade note

You can skip v0.1.3. To avoid the restart issue in the older updater, save your work, quit GitX completely, then drag the new GitX.app from the DMG into Applications.

## [0.1.3] - 2026-12-23

### Added

- **Git worktrees** — Create a linked worktree from a branch or commit, open it in a tab or window, and switch to the worktree that already has a branch checked out. The Worktrees tab supports locking, unlocking, moving, removing, and pruning stale records.
- **Visual conflict resolution** — Resolve text conflicts block by block, inspect the common ancestor in `diff3` files, or stage a file after resolving it externally. Binary and delete/modify conflicts offer whole-file choices.
- **In-progress operations** — The workspace banner shows the remaining conflicts and lets you finish or abort a merge, rebase, cherry-pick, or revert.

### Changed

- The sidebar groups linked worktrees under their parent repository. Global repository counts exclude duplicate worktrees, and file monitoring now covers shared Git metadata.
- Release builds now include both Apple silicon (`arm64`) and Intel (`x86_64`) in a universal binary.

### Fixed

- The branch drawer now refreshes the ahead count after commits, pushes, and manual refreshes.
- Narrow windows no longer clip the main workspace or its split panes.
- The AI commit assistant now reads non-streaming responses wrapped in a proxy's `body` object.

## [0.1.2] - 2026-12-22

### Added
- **IDEA-Style Changelists & Collapsible File Tree**:
  - Added file-level changelist model, reconciliation, and persistence (`ChangeList`), supporting custom color-coded groups, active changelist assignment, dedicated **New / Unversioned** grouping, and **Do Not Commit** protection with remembered path auto-grouping.
  - Added drag-and-drop file assignment across changelists, toggleable flat / collapsible directory tree views, and per-changelist exclusive commit selection with automatic commit draft sync, prefill from changelist name/comment, and composer auto-focus.
  - Added per-group and per-file rollback, shelve/stash, open source file, reveal in Finder, collapse/expand all groups, and full **Unified Patch** generation (`GitService.generatePatch`) for exporting `.patch` files or copying patches to clipboard (supporting both tracked and untracked files).
- **Zero-Dependency GitHub Releases Auto-Updater**:
  - Added `AppUpdateService` checking GitHub Releases API on launch (configurable) or manually from the app menu and Settings, with skip-version support, live download progress, SHA-256 checksum verification, quarantine cleanup (`xattr -cr`), and atomic in-place app replacement & relaunch (with safe manual `.dmg` fallback).
  - Added frosted-glass `UpdateSheet`, sidebar new-version badge, and Settings software update card.
- **Window Titlebar Double-Click Maximize & Restore**:
  - Added `WindowTitlebarInteraction` allowing double-clicking blank areas in the sidebar header or top tab bar to smoothly maximize to `screen.visibleFrame` and restore the previous frame while preserving single-click window dragging.
- **Frosted-Glass Floating Context Menus & Confirmation Sheets**:
  - Added `GlassContextMenu` (powered by `NSVisualEffectView` with 9-slice rounded masking, native window shadows, object summary headers, semantic icon badges, inline expandable submenus, and smart edge-flipping), `GlassMenuAnchorButton`, and `GlassConfirmSheet`.
- **Unit & Integration Tests**:
  - Added test suites covering changelist reconciliation/persistence/tree building/scoped commit & stash, Unified Patch generation, exclusive changelist draft sync, semantic version comparison & GitHub Release parsing, SHA-256 verification & install-target evaluation, titlebar zoom clamping, and floating menu edge-flipping layout.

### Changed
- **Changes View Theme Unification**: Replaced legacy system `.contextMenu`, card `Menu`, `.confirmationDialog`, and native commit checkboxes in `ChangesView` with custom frosted-glass menus, confirmation sheets, and themed checkboxes.

## [0.1.1] - 2026-12-22

### Added
- **Smart `FSEvents` Refresh**: Classified filesystem monitoring distinguishing worktree changes from `.git` metadata/ref events, ignoring transient `.lock` and `objects/` churn, with foreground ref-fingerprint checks, automatic external commit syncing, selection preservation, and automatic relative-time refresh.
- **Custom Repository Icons**: Support for setting, scaling, caching, replacing, resetting, and cleaning up custom per-repository icons across the sidebar, tab bar, dashboard, and workspace.
- **Full Runtime Bilingual Support (EN / 简体中文)**: Added localization infrastructure with persisted language preference, legacy settings decoding compatibility, localized date formatting, and complete Chinese/English coverage across dashboard, workspace, stats charts, and sheets.
- **Borderless Frosted-Glass Settings Window**: Added dedicated Settings entry button and redesigned the Settings window with frosted-glass styling.
- **Open-Source Documentation & Licensing**: Added bilingual `README.md` / `README.zh-CN.md` with UI and memory comparison screenshots, `CONTRIBUTING.md`, `CHANGELOG.md`, and MIT `LICENSE`.
- **Unit Tests**: Added coverage for `FSEvents` path classification, external commit sync & selection preservation, custom repository icon lifecycle, and language switching persistence.

### Changed
- **Global Frosted-Glass UI Unification**: Extended the design system with unified glass buttons, text inputs, filter capsules, and sheet containers; refined proportions and row spacing across the main shell, sidebar, active tab bar, overview, stats, workspace subviews, and all modal sheets.

## [0.1.0] - 2026-12-22

### Added
- **Native macOS Architecture**: SwiftUI + AppKit hybrid app powered by async system `git` CLI execution (`GitRunner` + `GitService`) with App Sandbox disabled for full SSH, GPG, Hooks, and LFS compatibility.
- **Modern Frosted-Glass Design System**: Light, Dark, and System theme modes with AppKit appearance synchronization, ambient canvas accents, and quick theme switcher.
- **Multi-Tab & Multi-Window Workspace**: Top active repository tab bar with pinned tabs, MRU quick switch (`⌃Tab`), smooth horizontal scrolling, drag-to-tear-off into standalone windows, and cross-window tab transfer with live drop-target highlights (`WindowSession`).
- **Workspace & Visual Commit Graph**: Repository workspace defaulting to Commit History with a pinned real-time Working Copy (WIP) row, collapsible Branch/Stash/Tag drawer (`⌥⌘B`), topological multi-branch graph layout, and full branch/tag/stash/commit actions.
- **Virtualized Diff & Hunk Staging**: AppKit `NSTableView`-virtualized diff renderer for large files, inline word-level diff highlights, fast truncation previews for oversized untracked files, and hunk-level stage/unstage/discard operations.
- **Sidebar Grouping & Sourcetree Migration**: Drag-and-drop repository grouping in the sidebar, folder scanning, URL cloning, `⌘K` Quick Switcher, and one-click import from Sourcetree's `browser.plist`.
- **Analytics & Contribution Heatmap**: Global and per-repository statistics dashboards with a single-`Canvas` 53-week Contribution Heatmap, current/longest streaks, weekly trend charts, author distribution, and hot-file rankings.
- **AI Commit Message Generator**: Optional OpenAI-compatible commit message generation supporting Ollama (local), OpenAI, DeepSeek, and custom endpoints.
- **App Icon**: Added frosted-glass macOS `AppIcon`.
- **Tests**: Added unit and integration tests covering diff parsing, graph layout, Porcelain v2 parsing, stats calculation, Sourcetree import, tab management, multi-window tear-off/transfer, theme persistence, and large untracked file truncation.

### Performance
- Combined repository status queries and moved diff/large-file preview parsing to background threads.
- Implemented lazy workspace loading, cached lists, virtualized file lists, and single-`Canvas` heatmap rendering with isolated hover states.
- Eliminated top tab bar horizontal-scroll reflow jitter and high-frequency window tracking.

### Fixed
- Fixed macOS sidebar drag-and-drop repository grouping and stale dimmed row opacity after dragging.
- Fixed vertical text wrapping on history branch range controls and truncated stats labels in the sidebar.
- Fixed tab bar layout expansion and replaced drag handling with a native mouse-tracking engine for reliable tear-off and cross-window transfers.
