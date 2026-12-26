# Contributing to GitX-Pro

GitX-Pro builds on [zcnovice’s GitX](https://github.com/zcnovice/GitX). Please report issues and propose changes for this version in [lijun-muzi/GitX-Pro](https://github.com/lijun-muzi/GitX-Pro). Include your GitX-Pro release, macOS version, and a short reproduction using fictional data.

## Getting started

Use macOS 15.5 or later with Git and Xcode. For the native Liquid Glass rendering path, use macOS 26 and a Swift 6.2 or newer compiler. Older supported systems use the compatibility path.

With repository access and an authenticated GitHub CLI, run the following commands.

```bash
gh repo clone lijun-muzi/GitX-Pro
cd GitX-Pro
git switch -c feat/your-feature-name
open GitX/GitX.xcodeproj
```

The Xcode scheme is still named `GitX`. It builds `GitX-Pro.app`. For a local ZIP, run `./scripts/build-pro.sh` from the project root. It uses the local architecture and writes an ad hoc signed package under `build/release/`. Local version defaults in the Xcode project can differ from the [latest release](https://github.com/lijun-muzi/GitX-Pro/releases/latest).

## Test in isolation

Use a temporary demo repository with synthetic commits, branches, tags, and worktrees. Use a local bare demo remote for push and fetch scenarios. Keep real repositories, including copies of them, out of tests and screenshots.

Isolate the app’s preferences, repository catalog, and window restoration state before running it or hosting tests. For example, use a separate macOS test account or a disposable VM. The app shares `~/Library/Application Support/GitX/` with GitX. Check the demo path and remotes before running Git operations.

```bash
xcodebuild test -project GitX/GitX.xcodeproj -scheme GitX -destination 'platform=macOS' -only-testing:GitXTests
```

## Testing Worktrees and Conflict Resolution

Run these Swift Testing suites from the repository root when changing worktree management or conflict resolution.

```bash
xcodebuild test -project GitX/GitX.xcodeproj -scheme GitX -destination 'platform=macOS' \
  -only-testing:GitXTests/GitWorktreeParserTests \
  -only-testing:GitXTests/AppStoreWorktreeHierarchyTests \
  -only-testing:GitXTests/GitWorktreeIntegrationTests \
  -only-testing:GitXTests/ConflictParserTests \
  -only-testing:GitXTests/GitConflictResolutionIntegrationTests
```

The integration tests use temporary Git repositories. For manual UI checks, use a disposable repository as well.

- **Worktrees** — Create a linked worktree, open it in a second window, and check that it appears under its parent without increasing the global repository count. Move it and verify that the sidebar opens the new path.
- **Conflicts** — Merge two branches that edit the same line. Check that **Save & Mark Resolved** stages the file and **Complete Merge** stays disabled until the last conflict is resolved. Repeat with a fresh conflict and verify that **Abort Merge** restores the pre-merge state.

## Commit & Branch Guidelines

Use [Conventional Commits](https://www.conventionalcommits.org/) for pull requests.

- `feat(<scope>): ...` — new user-facing feature
- `fix(<scope>): ...` — bug fix
- `perf(<scope>): ...` — performance improvement
- `style(<scope>): ...` — visual / design-system adjustment
- `refactor(<scope>): ...` — code restructuring without behavior change
- `test(<scope>): ...` — unit or integration tests
- `docs(<scope>): ...` — documentation updates
- `chore(<scope>): ...` — build or repository maintenance

## Development Guidelines

- **Keep it native & lightweight** — Prefer SwiftUI for standard views and AppKit virtualization (such as `NSTableView` or `Canvas`) for large datasets, keeping memory usage low and scrolling fluid.
- **Historical file diffs** — Reuse `DiffView` and keep unchanged sections collapsed by default. Follow the [manual expansion and wrapping guidelines](docs/history-diff-interaction.md).
- **Non-sandboxed `git` CLI architecture** — Use `GitRunner` and `GitService` to call the local Git executable and respect the user’s Git configuration.
- **Bilingual UI (`en` & `zh-CN`)** — All user-facing strings should use `L10n` / `lang.t("中文", "English")` so runtime language switching stays consistent across the entire app.
- **Design System consistency** — Reuse [InterfaceStyle](GitX/GitX/DesignSystem/InterfaceStyle.swift) and [NavigationLens](GitX/GitX/DesignSystem/NavigationLens.swift). Check the default white canvas, soft gradient, dark appearance, and reduced transparency.
- **Privacy & Security** — Never commit credentials, tokens, `.env` files, personal absolute paths (`/Users/...`), or private repository screenshots.
- **Tests** — Add or update unit tests in `GitX/GitXTests/` for parser, layout, persistence, refresh, or state-management changes.

## Pull Request Checklist

- [ ] Code builds cleanly in Xcode with no new warnings or errors.
- [ ] All relevant tests pass via `xcodebuild test`.
- [ ] Both Light and Dark themes have been checked for any UI changes.
- [ ] Any new user-facing text supports both English and Simplified Chinese.
- [ ] No sensitive data, local absolute paths, or build artifacts (`.dmg`, `DerivedData/`) are included.
- [ ] PR description clearly summarizes what changed and why (attach screenshots for UI changes).

## Releases

A push to `main` normally triggers [Publish GitX-Pro](.github/workflows/release.yml). The workflow increments the latest stable patch version, builds an Apple Silicon ZIP, verifies the package, and publishes a GitHub Release. For a documentation-only push that should leave the application version unchanged, use [GitHub’s skip instruction](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/skip-workflow-runs) `[skip ci]` in the commit message.

## License

By contributing to GitX-Pro, you agree that your contributions will be licensed under the [MIT License](LICENSE).
