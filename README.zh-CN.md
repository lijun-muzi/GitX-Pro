# GitX-Pro

<p align="center">
  <strong>基于 SwiftUI &amp; AppKit 原生打造的轻量、现代化 macOS Git 客户端。</strong><br/>
  更快、更省内存、毛玻璃视觉质感的 Sourcetree 替代方案。
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS%2015.5%2B-0A84FF?style=flat-square&logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5%20%7C%20SwiftUI%20%2B%20AppKit-F05138?style=flat-square&logo=swift">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-22C55E?style=flat-square">
</p>

<p align="center">
  <a href="README.md">English</a> | <strong>简体中文</strong>
</p>

<p align="center">
  <img src="docs/images/gitx-ui.jpg" alt="GitX 现代化毛玻璃 macOS 界面预览" width="100%">
</p>

---

## GitX-Pro v0.1.5

基于 [GitX](https://github.com/zcnovice/GitX) 的私有增强版。分支栏按目录分组，拖动右侧分隔线可以调整宽度，双击恢复默认。仓库工具栏新增 Git Flow 初始化和图标悬停提示。

## [v0.1.3](CHANGELOG.md#013---2026-12-23) 新功能

### 用工作树同时处理两个分支

手头的改动可以留在原目录。要审查另一个分支或临时修复问题，可以把它检出到独立目录。

1. 按 `⌥3`，选择**工作树 → 新建工作树**。也可以右键点击分支或历史提交，以它为起点创建工作树。
2. 选择**新建分支**、**已有分支**或**游离 HEAD**，指定目标目录。勾选**创建后在 GitX 中打开**，即可在新标签页中打开工作树。
3. 在侧边栏展开主仓库，切换已打开的工作树。如果分支已在其他工作树中检出，可以从分支列表点击**前往工作树**。

右键点击关联工作树可锁定、解锁、移动或移除它。**移除工作树**会删除对应目录，默认保留本地分支。**强制移除**可能永久丢弃未提交的改动。

### 在 GitX 中解决冲突

1. 打开**文件状态**（`⌥1`），选中冲突文件。对每个文本冲突块选择**保留当前**、**采用传入**、**保留双方**（可选顺序）或**微调**。如果文件使用 `diff3` 冲突标记，还可以查看共同祖先的内容。
2. 点击**保存并标记已解决**，将结果写入文件并暂存。遇到二进制文件冲突或删除与修改冲突时，可保留可用的文件版本或删除文件。
3. 所有文件解决后，在顶部横幅中完成合并，或继续变基、拣选、回退。也可以从横幅中止当前操作。

> 变基时，**当前**指目标分支（HEAD），**传入**指 Git 正在重放的那次提交。

---

## 为什么选择 GitX？

Sourcetree 等传统 macOS Git 客户端普遍存在界面老旧、多仓库驻留时内存暴涨的问题。**GitX** 从零基于原生 SwiftUI、关键路径 AppKit 虚拟化以及系统 `git` CLI 构建，兼顾极速响应、低内存占用与现代桌面视觉体验。

### 1. 极致低内存占用（约 76–100+ MB vs. Sourcetree 1.43 GB）

在真实日常多仓库使用场景下，GitX 的内存占用通常仅在 **76 MB～100 多 MB** 左右，相比 Sourcetree 降低约 **10～18 倍**：

<table>
  <tr>
    <th align="center">GitX（原生 SwiftUI + AppKit）</th>
    <th align="center">Sourcetree</th>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/images/memory-gitx.png" alt="GitX 内存占用：76 MB" width="400"><br/>
      <strong>76 MB</strong>
    </td>
    <td align="center">
      <img src="docs/images/memory-sourcetree.png" alt="Sourcetree 内存占用：1.43 GB" width="400"><br/>
      <strong>1.43 GB</strong>
    </td>
  </tr>
</table>

### 2. 更现代的 macOS 原生界面

GitX 告别拥挤陈旧的传统多栏界面与灰旧系统弹窗，采用全新的**毛玻璃设计系统（Frosted Glass）**、柔和环境光配色、浅色 / 深色 / 跟随系统三模式主题（`⇧⌘D`）、自定义仓库图标、基于 `NSVisualEffectView` 的**毛玻璃悬浮右键菜单与确认弹窗**，以及清晰的排版层次，天然融入现代 macOS 桌面审美。

### 核心能力对比：GitX vs. Sourcetree

| 对比维度 | GitX | Sourcetree |
| :--- | :--- | :--- |
| **内存占用** | **约 76–100+ MB**（实测 76 MB） | 同等场景下高达 **1.43 GB** |
| **界面与主题** | 现代毛玻璃视觉、毛玻璃悬浮菜单与弹窗、浅色/深色/系统主题、自定义仓库图标 | 传统桌面界面 |
| **变更列表与补丁** | IDEA 风格文件变更列表、防误提交保护、按组独占提交、可折叠目录树与 Unified Patch 导出 | 仅传统暂存区 |
| **多窗口与标签** | 标签固定置顶、`⌃Tab` 秒切最近项目、拖拽撕离独立窗口、跨窗口移入与双击标题栏最大化/还原 | 常规窗口标签页 |
| **Diff 渲染性能** | AppKit `NSTableView` 虚拟化大文件 Diff、行内词级高亮、大未跟踪文件快速截断预览 | 常规 Diff 视图 |
| **数据统计洞察** | 内置全局与单仓库 53 周提交热力图、连续提交天数、周趋势、贡献者与热点文件排行 | 无内置统计看板 |
| **AI 提交信息** | 内置支持 Ollama 本地模型、OpenAI、DeepSeek 及自定义兼容接口生成规范提交信息 | 无内置能力 |
| **实时自动刷新** | 原生 `FSEvents` 分类监听（工作区 vs. `.git` 元数据），自动同步外部提交并保留选区 | 基础刷新机制 |
| **应用内自动更新** | 内置 GitHub Releases 检查、SHA-256 校验与原子替换重启 | 依赖外部更新框架 |
| **Sourcetree 迁移** | 一键读取 `browser.plist` 导入已有仓库及分组结构 | — |
| **中英文双语** | 应用内实时切换简体中文 / English | 仅跟随系统 |

---

## 核心特性

- **一键迁移 Sourcetree 与高效仓库管理**：支持直接从 `~/Library/Application Support/SourceTree/browser.plist` 导入已有仓库与文件夹分组；提供批量目录扫描、URL 克隆、侧边栏拖拽分组、自定义项目图标以及 `⌘K` 全局快速切换。
- **IDEA 风格变更列表（Changelists）与补丁工作流**：
  - 支持在**变更列表**与传统**暂存区**模式间一键切换，按任务将未提交文件归类到带色标和备注的自定义分组，并独立展示**新增 / 未跟踪**文件分区。
  - 内置**不提交保护（Do Not Commit）**：保护本地配置或临时调试文件不被误提交，自动记忆保护路径并在下次修改时自动归入保护组。
  - 支持拖拽文件跨分组归类、平铺与**可折叠目录树视图**切换，以及覆盖分组标题、文件行、目录行与空白区的**毛玻璃悬浮右键菜单**。
  - **按组独占提交与草稿联动**：右键分组选择「只提交此分组...」自动独占勾选该组、自动保存/恢复并预填各分组的提交说明草稿、同步聚焦输入框。
  - 支持按组或按单文件**回滚改动**、**搁置 / 贮藏（Stash）**、**打开源文件 / 在 Finder 中显示**，以及生成完整 **Unified Patch**（导出 `.patch` 文件或一键复制到剪贴板，同时兼容已跟踪与未跟踪文件）。
- **浏览器级多标签与多窗口工作流**：顶部活跃标签栏支持固定置顶、`⌃Tab` 秒切最近仓库、`⇧⌘[` / `⇧⌘]` 切换相邻标签，支持将标签直接**拖拽撕离为新窗口**或**跨窗口拖拽移入**（带目标窗口高亮提示），并支持**双击侧边栏顶部或标签栏空白区**在工作区最大化与原尺寸间平滑切换。
- **可视化提交图谱与完整 Git 工作流**：
  - 拓扑多分支提交图谱，内置实时置顶的**工作区未提交改动（WIP）**行。
  - 可折叠的分支 / 贮藏 / 标签 / 工作树侧边栏（`⌥⌘B`）。
  - 支持文件级与 **Hunk 代码块级** 暂存、取消暂存与丢弃改动，提供行内词级高亮。
  - 基于 AppKit `NSTableView` 虚拟化的 Diff 渲染器，大文件滚动流畅；超大未跟踪文件自动快速截断预览。
  - 支持 Amend、Cherry-pick、Revert、Reset、Merge、Pull（可选 Rebase）、Push（可选推送标签 / Force-with-lease）、Fetch（自动 prune）以及一键 **Fetch All**（`⇧⌘F`）。
- **智能实时刷新（`FSEvents`）**：基于 macOS 原生 `FSEvents` 区分工作区文件变更与 `.git` 元数据变动，自动过滤 `.lock`、`objects/` 等瞬态噪声；在终端或 IDE 完成外部提交后自动同步并保留当前选中的提交记录。
- **私有仓库更新** 通过本机 GitHub CLI 查询 GitX-Pro 正式版本，校验 SHA-256、应用标识、版本和签名后自动替换并重启。
- **数据统计与提交热力图**：全局总览与单仓库统计看板，内置单 `Canvas` 绘制的 53 周贡献热力图、当前/最长连续提交天数、近 12 周提交趋势、贡献者分布及高频变更热点文件排行。
- **内置 AI 提交信息助手**：可选接入 **Ollama（本地）**、**OpenAI**、**DeepSeek** 或任意兼容 OpenAI 格式的自定义接口，根据当前已勾选变更列表文件或已暂存 Diff 一键生成规范的 Conventional Commits 提交信息。
- **100% 兼容系统原生 `git`**：采用非沙盒架构直接调用系统 `git` CLI，无缝沿用你本机的 SSH 密钥/代理、GPG 签名、`~/.gitconfig`、Git Hooks 与 Git LFS 配置。
- **中英文双语实时切换**：在设置窗口（`⌘,`）中一键切换简体中文 / English，即切即生效并自动持久化。

---

## 常用快捷键

| 快捷键 | 功能 |
| :--- | :--- |
| `⌘K` | 快速切换仓库 |
| `⌃Tab` | 切换上一个最近访问的仓库 |
| `⇧⌘[` / `⇧⌘]` | 上一个 / 下一个活跃标签 |
| `⇧⌘W` | 关闭当前仓库标签 |
| `⌘1` / `⌘2` | 全局总览 / 数据统计 |
| `⌥1` / `⌥2` / `⌥3` / `⌥4` | 文件状态 / 提交历史 / 分支贮藏 / 仓库统计 |
| `⌘\` | 显示 / 隐藏侧边栏 |
| `⌥⌘B` | 显示 / 隐藏分支栏 |
| `⇧⌘D` | 切换深色 / 浅色模式 |
| `⌘N` | 新建窗口 |
| `⇧⌘O` | 添加本地仓库 |
| `⇧⌘N` | 从 URL 克隆仓库 |
| `⌘R` | 刷新所有仓库状态 |
| `⇧⌘F` | 一键全部 Fetch |
| `⌘,` | 打开设置 |

---

## 运行环境与安装

### 环境要求

- **macOS 15.5** 及以上版本
- 系统已安装 `git`（随 Xcode Command Line Tools 自动提供）
- 应用内更新需要安装 GitHub CLI，在终端执行 `gh auth login`，并使用有权访问该私有仓库的账号。

### 安装与更新

1. 从 [GitX-Pro Releases](https://github.com/lijun-muzi/GitX-Pro/releases) 下载适合本机的 ZIP 文件。退出旧版 GitX 后解压，将 `GitX-Pro.app` 放到 `/Applications`。应用沿用原有仓库列表和设置。
2. 选择 **GitX-Pro → 检查更新…** 会下载并安装最新正式版，然后重启。启动时只提醒。草稿和预发布版不会触发安装。

### 自动发布

每次推送到 `main`，[Publish GitX-Pro](https://github.com/lijun-muzi/GitX-Pro/actions/workflows/release.yml) 都会按顺序运行。工作流将最新正式版的补丁号加一（如 `v0.1.5` → `v0.1.6`），用 [打包脚本](scripts/build-pro.sh) 构建并验证 Apple Silicon 安装包，再为这次推送的提交创建标签和 Latest Release。版本号与构建号直接写入安装包，无需修改 Xcode 项目或额外提交。

构建失败后可以在 Actions 里重跑。已经发布过的提交会跳过，已有标签不会被覆盖。发布使用 GitHub 自动提供的 `GITHUB_TOKEN`，客户端读取私有版本仍需本机登录 `gh`。

### 方式二：从源码编译运行

```bash
gh repo clone lijun-muzi/GitX-Pro
cd GitX-Pro
open GitX/GitX.xcodeproj
```

在 Xcode 中选择 **GitX** Scheme，按 `⌘R` 编译并运行。

也可以通过命令行运行单元与集成测试：

```bash
xcodebuild test -project GitX/GitX.xcodeproj -scheme GitX -destination 'platform=macOS' -only-testing:GitXTests
```

> **关于 App Sandbox**：GitX 有意关闭了 App Sandbox，以便直接调用系统 `git`、读取 `~/.ssh` 与 `~/.gitconfig` 并完整执行仓库 Git Hooks。

---

## 目录结构

```text
GitX/
├── GitX/
│   ├── Assets.xcassets/       # 应用图标 AppIcon 与强调色
│   ├── DesignSystem/          # Theme、GlassContextMenu（毛玻璃悬浮菜单）、GlassConfirmSheet（确认弹窗）
│   ├── Models/                # AppSettings、ChangeList、ContributionStats、GitBranch、GitCommit、GitDiff、
│   │                          # GitConflict、GitFileChange、GitWorktree、Repository
│   ├── Services/              # GitRunner、GitService、AppUpdateService、DiffParser、CommitGraphLayout、
│   │                          # DirectoryWatcher、StatsService、AICommitService、SourcetreeImporter、
│   │                          # RepoStorePersistence、RepoIconCache、Localization
│   ├── State/                 # AppStore、WindowSession、RepositoryWorkspaceModel
│   ├── Views/
│   │   ├── Dashboard/         # GlobalDashboardView（全局总览）
│   │   ├── Settings/          # SettingsView（设置窗口与软件更新卡片）
│   │   ├── Sheets/            # 工作树管理、变更列表、自动更新、克隆、扫描、快速切换、Sourcetree 导入等弹窗
│   │   ├── Sidebar/           # SidebarView（分组侧边栏与新版本徽标）
│   │   ├── Stats/             # ContributionHeatmapView、StatsDashboardView（统计与热力图）
│   │   ├── Workspace/         # 活跃标签栏、分支贮藏、文件状态/变更列表、Diff、冲突解决、提交历史、分支抽屉与工作区主视图
│   │   ├── MainView.swift
│   │   └── WindowTitlebarInteraction.swift
│   ├── ContentView.swift
│   ├── GitX.entitlements
│   └── GitXApp.swift
├── GitXTests/                 # 单元与端到端集成测试
├── GitXUITests/               # UI 测试
└── GitX.xcodeproj
```

---

## 更新日志与参与贡献

- [更新日志 (CHANGELOG.md)](CHANGELOG.md) — 查看版本演进与最新特性。
- [贡献指南 (CONTRIBUTING.md)](CONTRIBUTING.md) — 了解构建步骤、提交规范与 PR 检查清单。

## 开源协议

本项目基于 **MIT License** 开源，版权所有 © 2026 zcnovice。完整条款请参阅 [LICENSE](LICENSE)。
