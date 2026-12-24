import SwiftUI

private func fileMenuButtons(_ actions: [GlassMenuAction]) -> some View {
    ForEach(actions, id: \.title) { item in
        Button(action: item.action) {
            Label(item.title, systemImage: item.icon)
        }
    }
}

/// Capture the clicked path, not the workspace selection. Historical files
/// may have been renamed or deleted and need not exist in the working tree.
struct FileCopyMenu: View {
    let path: String
    let repositoryPath: String
    let lang: AppLanguage
    let copy: (String, String) -> Void

    var body: some View { fileMenuButtons(actions) }

    var glassEntries: [GlassMenuEntry] { actions.map(GlassMenuEntry.action) }

    var actions: [GlassMenuAction] {
        [
            GlassMenuAction(title: lang.t("复制文件名", "Copy File Name"), icon: "doc.on.doc", tint: .secondary) {
                copy((path as NSString).lastPathComponent, lang.t("已复制文件名", "Copied file name"))
            },
            GlassMenuAction(title: lang.t("复制相对路径", "Copy Relative Path"), icon: "link", tint: .secondary) {
                copy(path, lang.t("已复制相对路径", "Copied relative path"))
            },
            GlassMenuAction(title: lang.t("复制绝对路径", "Copy Absolute Path"), icon: "folder", tint: .secondary) {
                copy((repositoryPath as NSString).appendingPathComponent(path),
                     lang.t("已复制绝对路径", "Copied absolute path"))
            }
        ]
    }
}

extension FileCopyMenu {
    init(path: String, model: RepositoryWorkspaceModel, lang: AppLanguage) {
        self.init(path: path, repositoryPath: model.repository.path, lang: lang, copy: model.copyToClipboard)
    }
}

/// Limit open and reveal to working-tree rows so a historical path cannot open a different revision.
struct SourceFileMenu: View {
    let file: GitFileChange
    let lang: AppLanguage
    let open: (GitFileChange) -> Void
    let reveal: (GitFileChange) -> Void

    var body: some View { fileMenuButtons(actions) }

    var glassEntries: [GlassMenuEntry] { actions.map(GlassMenuEntry.action) }

    private var actions: [GlassMenuAction] {
        [
            GlassMenuAction(title: lang.t("打开源文件", "Open Source File"), icon: "arrow.up.forward.app", tint: Color(hex: 0x4A8EF7)) {
                open(file)
            },
            GlassMenuAction(title: lang.t("在 Finder 中显示", "Reveal in Finder"), icon: "folder", tint: Color(hex: 0x32B5AD)) {
                reveal(file)
            }
        ]
    }
}

extension SourceFileMenu {
    init(file: GitFileChange, model: RepositoryWorkspaceModel, lang: AppLanguage) {
        self.init(file: file, lang: lang, open: model.openSourceFile, reveal: model.revealSourceFileInFinder)
    }
}
