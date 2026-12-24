import AppKit
import SwiftUI

struct GitAccessSettings: View {
    @Environment(\.appLanguage) private var lang
    @State private var draft = GlobalGitIdentity()
    @State private var original: GlobalGitIdentity?
    @State private var saving = false
    @State private var saved = false
    @State private var identityError: String?
    @State private var inventory = SSHInventory()
    @State private var scanning = false
    @State private var scanError: String?
    @State private var sheet: KeySheet?
    @State private var generatedID: String?
    @State private var copiedID: String?

    private let config = GlobalGitConfig()
    private let ssh = SSHKeyService()

    private enum KeySheet: Identifiable {
        case generate
        case load(SSHKeyInfo)

        var id: String {
            if case .load(let key) = self { return key.id }
            return "generate"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            identityCard
            sshCard
        }
        .task { await readIdentity() }
        .task { await refreshKeys() }
        .sheet(item: $sheet) { action in
            switch action {
            case .generate:
                SSHKeySheet(service: ssh, existing: nil, email: original?.email ?? "") { id in
                    generatedID = id
                    Task { await refreshKeys() }
                }
            case .load(let key):
                SSHKeySheet(service: ssh, existing: key, email: "") { _ in
                    Task { await refreshKeys() }
                }
            }
        }
    }

    private var identityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SettingsCardHeader(title: lang.t("全局 Git 身份", "Global Git Identity"),
                                   icon: "person.crop.circle", tint: .blue)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(lang.t("保存更改", "Save Changes")) { Task { await saveIdentity() } }
                    .buttonStyle(GlassPrimaryButtonStyle(size: .compact))
                    .disabled(saving || original == nil || draft.trimmed == original || draft.validationError != nil)
            }
            Group {
                SettingsInputRow(label: lang.t("用户名", "Name")) {
                    TextField("user.name", text: $draft.name)
                }
                SettingsInputRow(label: lang.t("邮箱", "Email")) {
                    TextField("user.email", text: $draft.email)
                }
            }
            .textFieldStyle(.plain)
            .disabled(original == nil || saving)
            .onChange(of: draft) { if draft != original { saved = false } }

            Text(lang.t("用于新提交，仓库局部设置优先。清空字段并保存可移除对应的全局值。",
                        "Applies to new commits. Repository settings take precedence. Clear a field and save to unset it."))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let identityError {
                HStack {
                    Text(identityError).foregroundStyle(.red)
                    Spacer()
                    Button(lang.t("重新载入", "Reload")) { Task { await readIdentity() } }
                }.font(.caption)
            } else if let error = draft.validationError {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if saved {
                Label(lang.t("已保存全局身份", "Global identity saved"), systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            }
        }
        .glassCard()
    }

    private var sshCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SettingsCardHeader(title: lang.t("SSH 密钥", "SSH Keys"), icon: "key.fill", tint: .orange)
                Spacer()
                if scanning { ProgressView().controlSize(.small) }
                Button { Task { await refreshKeys() } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(lang.t("刷新密钥", "Refresh keys"))
                .help(lang.t("刷新密钥", "Refresh keys"))
                Button { sheet = .generate } label: {
                    Label(lang.t("生成密钥", "Generate Key"), systemImage: "plus")
                }
                .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
            }
            .disabled(scanning)

            Text(lang.t("将公钥添加到 Git 托管平台，并使用 SSH 远端地址。自定义或加密密钥可加载到 SSH 代理。",
                        "Register the public key with your Git host and use an SSH remote. Load custom or encrypted keys into the SSH agent."))
                .font(.caption).foregroundStyle(.secondary)
            if let scanError {
                Text(scanError).foregroundStyle(.red).font(.caption)
            } else if !scanning && inventory.keys.isEmpty {
                Label(lang.t("暂无 SSH 密钥", "No SSH keys found"), systemImage: "key")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            ForEach(inventory.keys) { key in
                GlassHairlineDivider()
                keyRow(key)
            }
            if !scanning && !inventory.agentAvailable {
                Text(lang.t("SSH 代理未连接，仍可生成和复制公钥。", "SSH agent unavailable. You can still generate keys and copy public keys."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .glassCard()
    }

    private func keyRow(_ key: SSHKeyInfo) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(key.inAgent && !key.hasPrivateFile && key.name == "SSH Agent" ? key.comment ?? key.name : key.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .help([key.id, key.comment].compactMap { $0 }.joined(separator: "\n"))
                    if !key.algorithm.isEmpty { StatusBadgePill(text: key.algorithm, tint: .secondary) }
                    if key.inAgent {
                        StatusBadgePill(text: lang.t("已加载", "Loaded"), tint: .green)
                    } else if key.id == generatedID {
                        StatusBadgePill(text: lang.t("新生成", "New"), tint: .blue)
                    } else if !key.hasPrivateFile && key.publicKey != nil {
                        StatusBadgePill(text: lang.t("仅公钥", "Public only"), tint: .secondary)
                    }
                }
                if let fingerprint = key.fingerprint {
                    Text(fingerprint).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(fingerprint).textSelection(.enabled)
                } else {
                    Text(lang.t("没有可用的公钥文件", "No readable public key file"))
                        .font(.caption).foregroundStyle(.orange)
                }
                if !key.hosts.isEmpty {
                    let hosts = key.hosts.joined(separator: ", ")
                    Text("Host  \(hosts)").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).help(hosts)
                }
            }
            Spacer(minLength: 0)
            if key.hasPrivateFile && !key.inAgent && inventory.agentAvailable {
                Button(lang.t("加载到代理", "Load into Agent")) { sheet = .load(key) }
                    .buttonStyle(.link).font(.caption).fixedSize()
            }
            Button {
                guard let pub = key.publicKey else { return }
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(pub, forType: .string) { copiedID = key.id }
            } label: {
                let copied = copiedID == key.id
                Label(copied ? lang.t("已复制", "Copied") : lang.t("复制公钥", "Copy Public Key"),
                      systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(GlassSecondaryButtonStyle(size: .compact))
            .fixedSize()
            .disabled(key.publicKey == nil)
            .task(id: copiedID) {
                guard copiedID == key.id else { return }
                try? await Task.sleep(for: .milliseconds(1500))
                if !Task.isCancelled { copiedID = nil }
            }
        }
        .frame(minHeight: 44)
    }

    private func readIdentity() async {
        do {
            let value = try await config.load()
            draft = value
            original = value
            identityError = nil
        } catch { identityError = error.localizedDescription }
    }

    private func saveIdentity() async {
        guard let original, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let value = try await config.save(draft, replacing: original)
            self.original = value
            draft = value
            identityError = nil
            saved = true
        } catch { identityError = error.localizedDescription }
    }

    private func refreshKeys() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        do {
            inventory = try await ssh.inventory()
            if let generatedID, let index = inventory.keys.firstIndex(where: { $0.id == generatedID }) {
                let new = inventory.keys.remove(at: index)
                inventory.keys.insert(new, at: 0)
            }
            scanError = nil
        } catch { scanError = error.localizedDescription }
    }
}

private struct SSHKeySheet: View {
    let service: SSHKeyService
    let existing: SSHKeyInfo?
    let email: String
    let completed: (String) -> Void
    @Environment(\.appLanguage) private var lang
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var algorithm: SSHAlgorithm = .ed25519
    @State private var comment = ""
    @State private var protect = true
    @State private var phrase = ""
    @State private var confirmation = ""
    @State private var busy = false
    @State private var error: String?

    private var generating: Bool { existing == nil }
    private var mismatch: Bool { generating && protect && phrase != confirmation }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(generating ? lang.t("生成 SSH 密钥", "Generate SSH Key") : lang.t("加载到 SSH 代理", "Load into SSH Agent"),
                  systemImage: "key.fill")
                .font(.headline)
            if let existing {
                Text(existing.name).font(.body.monospaced()).lineLimit(1).truncationMode(.middle)
                Text(lang.t("仅加载到当前代理，未设置密码短语时请留空。", "Loads into the current agent. Leave blank for an unencrypted key."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                SettingsInputRow(label: lang.t("密钥名称", "File name")) {
                    TextField("id_ed25519", text: $name)
                }
                Picker(lang.t("算法", "Algorithm"), selection: $algorithm) {
                    ForEach(SSHAlgorithm.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .onChange(of: algorithm) { old, new in
                    if name == service.suggestedName(for: old) { name = service.suggestedName(for: new) }
                }
                SettingsInputRow(label: lang.t("注释", "Comment")) {
                    TextField(lang.t("可选", "Optional"), text: $comment)
                }
                Text("~/.ssh/\(name)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Toggle(lang.t("使用密码短语保护私钥", "Protect private key with a passphrase"), isOn: $protect)
            }
            if protect {
                SettingsInputRow(label: lang.t("密码短语", "Passphrase")) {
                    SecureField("", text: $phrase)
                }
                if generating {
                    SettingsInputRow(label: lang.t("再次输入", "Confirm")) {
                        SecureField("", text: $confirmation)
                    }
                    if mismatch && !confirmation.isEmpty {
                        Text(lang.t("两次密码短语不一致", "Passphrases do not match")).font(.caption).foregroundStyle(.red)
                    }
                }
            } else {
                Text(lang.t("私钥将不加密，获得文件的人可直接使用它。", "Anyone with the unencrypted private key can use it."))
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(lang.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(generating ? lang.t("生成", "Generate") : lang.t("加载", "Load")) {
                    Task { await submit() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(generating && (name.isEmpty || mismatch || (protect && phrase.isEmpty)))
            }
        }
        .textFieldStyle(.plain)
        .padding(22).frame(width: 460)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            if generating {
                name = service.suggestedName(for: algorithm)
                comment = email
            }
        }
    }

    private func submit() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let id: String
            if let existing {
                try await service.addToAgent(existing, passphrase: phrase)
                id = existing.id
            } else {
                id = try await service.generate(name: name, algorithm: algorithm, comment: comment,
                                                passphrase: protect ? phrase : "")
            }
            phrase = ""
            confirmation = ""
            completed(id)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
