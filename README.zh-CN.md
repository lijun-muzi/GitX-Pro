<p align="center">
  <img src="GitX/GitX/Assets.xcassets/AppIcon.appiconset/icon_128x128.png" alt="" width="88">
</p>
<h1 align="center">GitX-Pro</h1>
<p align="center">
  一款原生 macOS Git 客户端。在多个仓库间切换，沿提交图追踪改动，按任务整理提交。
</p>
<p align="center">
  <strong>简体中文</strong> · <a href="README.md">English</a> ·
  <a href="https://github.com/lijun-muzi/GitX-Pro/releases/latest">下载最新版</a> ·
  <a href="CHANGELOG.md">更新记录</a> · <a href="https://github.com/zcnovice/GitX">原项目 GitX</a>
</p>

![GitX-Pro 浅色模式。左侧按组管理仓库，中间展开 feature 分支，右侧同时显示提交图、作者邮箱和文件差异。](docs/images/gitx-pro-history-zh.png)

## 项目由来

GitX-Pro 是我在 [zcnovice 的 GitX](https://github.com/zcnovice/GitX) **v0.1.4** 基础上二次开发、独立维护的版本。我希望在几个仓库间来回切换时，能快速找到一条提交所属的分支，看清改动的上下文，再回到手头的工作。

特别感谢 [zcnovice](https://github.com/zcnovice) 和 GitX 的贡献者。你们用 SwiftUI 和 AppKit 搭建了多仓库工作区，实现了变更列表、工作树、冲突解决和提交统计。正因为你们选择用 MIT 协议开放源码，我才能沿用这些成果，继续打磨日常开发中常用的功能。

## GitX-Pro 做了哪些改进

| 使用场景 | 在 GitX-Pro 中怎么做 |
| --- | --- |
| 多仓库切换 | 鼠标滚轮可横向滚动顶部标签栏。每个窗口会复用最近访问的最多 4 个工作区，减少来回切换时重新构建提交图和差异视图的开销。 |
| 追踪提交 | 在「提交历史」里分别填写提交人和邮箱，配合描述、哈希、分支或标签、日期范围缩小结果。拖动表头分隔线可调整列宽。 |
| 管理分支 | 本地与远程分支按目录折叠。切换远程分支时，使用或新建对应的本地跟踪分支。删除前默认只选本地，同时删除远程分支需明确选择并通过合并检查。 |
| 使用 Git Flow | 从工具栏初始化或识别已有配置，创建和完成功能、发布、补丁分支，按需打标签或推送。 |
| 核对改动 | 展开差异中省略的未修改行，选取路径文字，或从文件菜单复制路径、在访达中显示和打开源文件。 |
| 调整外观 | 侧栏、标签和工具栏采用 Liquid Glass 风格。浅色模式默认纯白，另有柔和渐变、深色和跟随系统选项。玻璃透明度独立可调，代码区保持实底。 |
| 配置 Git | 在「设置 → Git 与 SSH」中修改全局用户名和邮箱、生成 SSH 密钥、复制公钥或将密钥加载到 SSH 代理。 |

## 从文件改动到一次提交

按 `⌥1` 打开「文件状态」，可在「变更列表」和 Git 原生「暂存区」之间切换。下图中，路线标记和示例数据已勾选，缓存改动和新建文件留给下一次提交。点击右侧的「8 行未修改」就能查看函数上方的上下文。

![GitX-Pro 深色模式。TrailKit 的四个文件中选中了两个，右侧展示 Waypoint.swift 的行内差异，左下方是本次提交说明。](docs/images/gitx-pro-changes-zh.png)

- **拆分任务**　把文件拖到不同变更列表，按组提交或导出补丁。暂存区模式支持按代码块暂存、取消暂存或丢弃改动。
- **临时切走**　右键分支或历史提交，创建独立工作树。当前目录的未提交改动可以原样保留。
- **解决冲突**　逐块选择当前版本、传入版本、保留双方或手动编辑。保存并标记已解决后，可从顶部横幅继续或中止当前操作。

## 一眼看清多个仓库

按 `⌘1` 打开「全局总览」，筛出有改动、待推送或路径失效的仓库。将鼠标悬停在热力图上，可以查看当天各仓库的提交分布。按 `⌘2` 查看跨仓库统计，或在仓库内按 `⌥4` 查看贡献者和经常变动的文件。

![GitX-Pro 柔和渐变底色下的全局总览，显示 10 个示例仓库的状态、近一年提交热力图和仓库卡片。](docs/images/gitx-pro-overview-zh.png)

*以上截图均来自 GitX-Pro v0.1.36，使用隔离的演示仓库和虚构数据。*

## 安装与更新

正式版提供 **Apple Silicon（arm64）** 安装包，需要 **macOS 15.5 或更高版本**和本机 `git`。访问本仓库的发行版需要仓库读取权限。

1. 从 [最新正式版](https://github.com/lijun-muzi/GitX-Pro/releases/latest) 下载 `GitX-Pro-v<版本号>-arm64.zip`。解压后，将 `GitX-Pro.app` 拖入「应用程序」。
2. 打开应用，按 `⇧⌘O` 添加本地仓库，或用 `⇧⌘N` 从 URL 克隆。也可以扫描目录或从 Sourcetree 导入仓库与分组。
3. 如需应用内升级，安装 [GitHub CLI](https://cli.github.com/)，在终端运行 `gh auth login`，使用有权访问本仓库的账号登录 GitHub.com。应用会在 `/opt/homebrew/bin/gh` 或 `/usr/local/bin/gh` 查找它。

启动时的自动检查只提醒有新版本。**手动选择「GitX-Pro → 检查更新…」前请先保存工作**。检测到新版后，应用会下载并校验 SHA-256。在可自动升级的安装位置，应用还会核对标识、版本和签名，然后替换并重启。若安装目录不可写，可退出应用后手动替换。

> 发行包使用本地临时签名（ad hoc），未经过 Apple 公证。仓库列表与设置沿用 `~/Library/Application Support/GitX/`，与原版共用这个目录。

### 可选的 AI 提交助手

默认关闭。可在「设置 → AI 助手」中选择本地 Ollama、OpenAI、DeepSeek 或自定义兼容接口。点击生成时，应用会把已勾选或已暂存的差异内容发送给配置的服务。使用外部服务前请确认代码可以共享。API 密钥随设置保存在本机 `settings.json`，请勿分享该文件。

## 常用快捷键

| 快捷键 | 操作 |
| --- | --- |
| `⌘K` / `⌃Tab` | 搜索并切换仓库 / 返回上一个仓库 |
| `⇧⌘[` / `⇧⌘]` / `⇧⌘W` | 上一个标签 / 下一个标签 / 关闭当前标签 |
| `⌥1` / `⌥2` / `⌥3` / `⌥4` | 文件状态 / 提交历史 / 分支贮藏 / 仓库统计 |
| `⌘\` / `⌥⌘B` | 显示或隐藏项目侧栏 / 分支栏 |
| `⌘R` / `⇧⌘F` | 刷新仓库状态 / 抓取全部仓库 |
| `⇧⌘D` / `⌘,` | 切换深浅色 / 打开设置 |

## 从源码构建

```bash
gh repo clone lijun-muzi/GitX-Pro
cd GitX-Pro
open GitX/GitX.xcodeproj
```

在 Xcode 中选择 `GitX` 方案。也可运行 `./scripts/build-pro.sh`，在 `build/release/` 获取本机构建的 ZIP。正式版的版本号和构建号由 [GitHub Actions](.github/workflows/release.yml) 注入。开发环境与测试隔离方式见[贡献指南](CONTRIBUTING.md)。

## 致谢与许可

液态玻璃标签的运动和折射参考了 Bilal Abdullah Gürşen 的 [liquid-glass](https://github.com/bilalgursen/liquid-glass) 与 [LeiBox 组件示例](https://leibox.pantoria.cn/docs/animations/liquid-glass-tabs)。

沿用原项目的 [MIT 许可证](LICENSE)，保留原作者版权声明 © 2026 zcnovice。
