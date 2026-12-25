<p align="center">
  <img src="GitX/GitX/Assets.xcassets/AppIcon.appiconset/icon_128x128.png" alt="" width="88">
</p>
<h1 align="center">GitX-Pro</h1>
<p align="center">
  A native Git client for macOS. Switch repositories, trace a change through the commit graph, and build a commit one task at a time.
</p>
<p align="center">
  <a href="README.zh-CN.md">简体中文</a> · <strong>English</strong> ·
  <a href="https://github.com/lijun-muzi/GitX-Pro/releases/latest">Download</a> ·
  <a href="CHANGELOG.md">Changelog</a> · <a href="https://github.com/zcnovice/GitX">Upstream GitX</a>
</p>

![GitX-Pro in light mode, showing grouped repositories, the feature branch tree, a commit graph with author emails, and a diff for the selected commit.](docs/images/gitx-pro-history-en.png)

## Built on GitX

GitX-Pro is my independently maintained fork of [zcnovice’s GitX](https://github.com/zcnovice/GitX), starting from **v0.1.4**. I wanted to move between repositories, find the branch behind a commit, read the surrounding code, and get back to the change I was working on.

Thank you to [zcnovice](https://github.com/zcnovice) and the GitX contributors for building the native SwiftUI and AppKit workspace, including changelists, worktrees, conflict resolution, and statistics. Sharing that work under the MIT license gave me the foundation to keep improving the parts of GitX I rely on most.

## What changed in GitX-Pro

| Task | How it works in Pro |
| --- | --- |
| Switch repositories | Scroll along the tab strip with a mouse wheel. Each window reuses up to four recently visited workspaces to avoid rebuilding the graph and diff on every switch. |
| Trace a commit | Filter by author name and email separately. Combine them with a message, SHA, branch or tag, and date range. Drag a column divider to make room for long values. |
| Manage branches | Browse local and remote branches in collapsible folders. Selecting a remote branch checks out or creates a local tracking branch. Deletion defaults to local only. Removing the remote branch too requires an explicit choice and merge checks. |
| Use Git Flow | Initialize Git Flow or use an existing configuration. Start and finish feature, release, and hotfix branches from the toolbar, with tagging and push options. |
| Review a diff | Expand hidden lines, select path text, copy a file path, reveal a file in Finder, or open the source file. |
| Adjust the interface | Liquid Glass controls sit above an opaque code view. Light mode defaults to a white background. Choose a soft gradient, switch to dark mode, or follow macOS. Glass transparency has its own slider. |
| Configure Git | Open **Settings → Git & SSH** to edit your global name and email, generate SSH keys, copy a public key, or load a key into the SSH agent. |

## Build a focused commit

Press `⌥1` to open **Changes** and choose **Changelists** or Git’s **Staging** area. In this example, only the trail markers and sample data are checked. The cache changes and the new file stay out of this commit. Click **8 unchanged lines** to see the code above the first edit.

![GitX-Pro in dark mode with two of four files selected, inline changes to Waypoint.swift, and a draft commit message.](docs/images/gitx-pro-changes-en.png)

- **Split your work.** Drag files into separate changelists, commit a group, or export a patch. In staging mode, stage, unstage, or discard individual hunks.
- **Review another branch.** Right-click a branch or commit to create a separate worktree. Your edits stay in the original directory.
- **Resolve conflicts.** Choose either side, keep both, or edit each block. Save and mark the file resolved, then use the banner to continue or abort the operation.

## See all your repositories

Press `⌘1` for **Overview**. Filter for changes, unpushed commits, or missing repositories. Hover over a day in the heatmap to see which projects you worked on. Use `⌘2` for cross-repository statistics or `⌥4` inside a repository to explore contributors and frequently edited files.

![Overview with the optional soft gradient, a year of activity across ten demo repositories, and cards showing each working tree’s status.](docs/images/gitx-pro-overview-en.png)

*All screenshots show GitX-Pro v0.1.36 running with isolated demo repositories and fictional data.*

## Install and update

Release builds target **Apple Silicon (arm64)** and require **macOS 15.5 or later** and a local `git` executable. You need read access to this repository to download releases.

1. Download `GitX-Pro-v<version>-arm64.zip` from the [latest release](https://github.com/lijun-muzi/GitX-Pro/releases/latest). Unzip it and drag `GitX-Pro.app` into **Applications**.
2. Press `⇧⌘O` to add a local repository or `⇧⌘N` to clone from a URL. You can also scan a folder or import repositories and groups from Sourcetree.
3. For in-app updates, install the [GitHub CLI](https://cli.github.com/) and run `gh auth login` for GitHub.com with an account that can read this repository. GitX-Pro looks for `gh` in `/opt/homebrew/bin` and `/usr/local/bin`.

Startup checks only notify you. **Save your work before choosing GitX-Pro → Check for Updates…** A manual check downloads a newer stable release and verifies its SHA-256 digest. For automatic installation, GitX-Pro also checks the bundle identifier, version, and signature before replacing the app and restarting. If the install location isn’t writable, quit the app and replace it manually.

> Release builds use an ad hoc signature and are not notarized by Apple. GitX-Pro shares the repository list and preferences in `~/Library/Application Support/GitX/` with the original GitX.

### Optional AI commit messages

The assistant is off by default. In **Settings → AI Assistant**, choose local Ollama, OpenAI, DeepSeek, or a compatible endpoint. Generating a message sends the selected or staged diff to that service. Check that the code can be shared before using a remote provider. Keep your local `settings.json` private because it stores the configured API key.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘K` / `⌃Tab` | Search repositories / Return to the previous repository |
| `⇧⌘[` / `⇧⌘]` / `⇧⌘W` | Previous tab / Next tab / Close tab |
| `⌥1` / `⌥2` / `⌥3` / `⌥4` | Changes / History / Branches & Stashes / Repository Stats |
| `⌘\` / `⌥⌘B` | Toggle the sidebar / Toggle the branch drawer |
| `⌘R` / `⇧⌘F` | Refresh repository status / Fetch all repositories |
| `⇧⌘D` / `⌘,` | Toggle light and dark mode / Open Settings |

## Build from source

```bash
gh repo clone lijun-muzi/GitX-Pro
cd GitX-Pro
open GitX/GitX.xcodeproj
```

Select the `GitX` scheme in Xcode. Alternatively, run `./scripts/build-pro.sh` to build a ZIP under `build/release/`. [GitHub Actions](.github/workflows/release.yml) supplies the version and build numbers for official releases. See the [contributing guide](CONTRIBUTING.md) for development and isolated testing.

## Credits and license

The glass tab motion and refraction draw on Bilal Abdullah Gürşen’s [liquid-glass](https://github.com/bilalgursen/liquid-glass) and the [LeiBox examples](https://leibox.pantoria.cn/docs/animations/liquid-glass-tabs).

GitX-Pro retains the upstream [MIT license](LICENSE) and copyright notice. Copyright © 2026 zcnovice.
