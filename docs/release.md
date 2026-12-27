# 自动发布与排队处置

推送到 `main` 会触发 [Publish GitX-Pro](../.github/workflows/release.yml)。保留同一工作流、`gitx-pro-main-release` 并发组和 `queue: max`。按 GitHub 进入并发队列的次序串行处理，实际入队顺序可能与推送时间不同。已被 Latest 覆盖的旧提交通过校验后跳过。版本取最新正式标签的下一个补丁号，Build 沿用工作流运行序号加 6。重跑保留原序号，新的手动运行有新序号，因此取消或跳过后 Build 可能有空号。

- Linux 先检查提交仍属于 `main`、Latest、标签及可见的发行记录。已发布的提交还会校验附件大小、SHA-256、应用标识、版本及主程序条目。该检查不安装应用，也不能替代 macOS 验签。
- 默认在 [标准 Intel 主机](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) `macos-26-intel` 上[交叉编译](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary/)。正式包固定为 macOS 15.5+ 的单架构 arm64 ZIP，使用 ad hoc 签名。独立运行 `scripts/build-pro.sh` 仍默认采用本机架构。
- 在 Actions 中分开看 Linux 检查、Mac 分配及初始化、编译验签、发布核验。摘要中的等待值从预检结束算至 Mac 首步，包含调度与启动开销。若 Mac 尚无运行器且没有步骤，仅记录当前等待时长。容量通知也可能出现在成功运行中。

## 切换到原生主机

1. 持续排队时先查看同一提交和并发组的运行。仍在排队、已开始或发布状态不明时，禁止并行补发。优先等待已有运行结束。若需取消，须先获授权并确认目标仍无运行器、无执行步骤。
2. 确认旧运行已终止，没有竞争任务。核对 `main` 仍为待发 SHA、Latest 和前一标签未变、目标标签及发行版（含草稿）均不存在。已有版本、部分上传或校验失败时，先核查标签指向和线上资产，勿覆盖或重复创建。
3. 获得发布授权后，在同一个 **Publish GitX-Pro → Run workflow** 中选择 `main` 和 `macos-26`，只启动一次。手动运行使用当时的分支头。Re-run 会沿用原来的机型选择。外部应急发布同样须先完成上述终态与版本检查，采用精确 SHA、官方脚本和批准的构建号。
4. 完成后核对 Latest、标签提交及唯一 ZIP 的上传状态、大小与摘要。重新下载到独立临时目录，核对 SHA-256、应用标识、版本、Build、arm64 和严格签名，不启动客户端。
