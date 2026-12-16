// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Foundation
import ApelinProtocol

@MainActor struct DevelopmentGitSettingsView: View {
    @State private var settings: GitSettingsResponse?
    @State private var authorName = ""
    @State private var authorEmail = ""
    @State private var host = "github.com"
    @State private var username = ""
    @State private var secret = ""
    @State private var busy = false
    @State private var status: String?
    @State private var removal: String?
    @State private var confirmRemoval = false
    @State private var deviceLogin = false
    var body: some View {
        Form {
            Section("提交作者") {
                TextField("姓名", text: $authorName)
                TextField("邮箱", text: $authorEmail).keyboardType(.emailAddress).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                Button("保存作者") { Task { await saveAuthor() } }.disabled(busy || settings == nil)
            }
            Section("已保存的 HTTPS 凭据（不返回密钥）") {
                if let settings {
                    if settings.credentials.isEmpty { Text("未配置凭据").foregroundColor(.secondary) }
                    ForEach(settings.credentials, id: \.host) { credential in
                        HStack {
                            VStack(alignment: .leading) { Text(credential.host); Text(credential.username).font(.caption).foregroundColor(.secondary) }
                            Spacer()
                            Button(role: .destructive) { removal = credential.host; confirmRemoval = true } label: { Image(systemName: "trash") }
                        }
                    }
                } else { Text("尚未读取原生设置") }
                Button("刷新") { Task { await load() } }.disabled(busy)
                Button("GitHub 设备码登录…") { deviceLogin = true }.disabled(busy)
            }
            Section("发布") {
                NavigationLink("创建 / 关联软件源发布仓库") { DevelopmentDistributionRepositoryView() }
                Text("GitHub Pages APT 软件源，以及源卡片、模板更新和取消关联。项目发布入口位于构建与分发。").font(.caption).foregroundColor(.secondary)
            }
            Section {
                TextField("主机（如 github.com，可含端口）", text: $host).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                TextField("用户名", text: $username).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                SecureField("Token / 访问密钥", text: $secret).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                Button("安全保存到原生钥匙串") { Task { await saveCredential() } }
                    .disabled(busy || host.trimmingCharacters(in: .whitespaces).isEmpty || username.trimmingCharacters(in: .whitespaces).isEmpty || secret.isEmpty)
            } header: { Text("添加 / 替换主机凭据") } footer: {
                Text("密钥只作为 gitCredentialSet 的敏感请求传递，不写项目、日志或 UserDefaults。GitHub 发布仓库和 workflow 需要相应权限。保存不会自动提交或推送。")
            }
            if busy { ProgressView("等待原生结果…") }
            if let status { Section("结果") { Text(status).textSelection(.enabled) } }
        }
        .navigationTitle("Git 设置")
        .task { await load() }
        .refreshable { await load() }
        .onDisappear { secret = "" }
        .sheet(isPresented: $deviceLogin, onDismiss: { Task { await load() } }) {
            MinisNavigationStack { DevelopmentGitHubLoginView() }
        }
        .confirmationDialog("移除 \(removal ?? "") 的凭据？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) { if let removal { Task { await remove(removal) } } }
        } message: { Text("此主机将无法认证，直到重新配置。软件源关联和远程仓库不会删除。") }
    }
    private func load() async {
        guard !busy else { return }; busy = true
        defer { busy = false }
        do {
            let value = try await DevelopmentAPI.send(GitSettingsRequest())
            settings = value; authorName = value.authorName ?? ""; authorEmail = value.authorEmail ?? ""
        } catch { status = DevelopmentGitJSON.error(error) }
    }
    private func saveAuthor() async {
        busy = true; defer { busy = false }
        do {
            let name = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
            let email = authorEmail.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try await DevelopmentAPI.send(GitAuthorSetRequest(authorName: name.isEmpty ? nil : name, authorEmail: email.isEmpty ? nil : email))
            status = "作者已保存。"
        } catch { status = DevelopmentGitJSON.error(error) }
    }
    private func saveCredential() async {
        busy = true
        let token = secret
        secret = ""
        defer { busy = false }
        do {
            _ = try await DevelopmentAPI.send(GitCredentialSetRequest(host: host.trimmingCharacters(in: .whitespacesAndNewlines), username: username.trimmingCharacters(in: .whitespacesAndNewlines), token: token))
            settings = try await DevelopmentAPI.send(GitSettingsRequest())
            status = "凭据已安全保存。"
        } catch {
            // A credential failure must not echo a token-bearing native diagnostic.
            status = "凭据未确认保存。请检查主机、用户名、权限或运行时确认，刷新查看状态。密钥输入已清除。"
        }
    }
    private func remove(_ host: String) async {
        busy = true; defer { busy = false }
        do {
            _ = try await DevelopmentAPI.send(GitCredentialRemoveRequest(host: host))
            settings = try await DevelopmentAPI.send(GitSettingsRequest())
            status = "凭据已移除。"
        } catch { status = DevelopmentGitJSON.error(error) }
    }
}
