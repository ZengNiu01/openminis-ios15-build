// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Foundation
import UIKit
import ApelinProtocol

@MainActor struct DevelopmentGitHubLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var code: DevelopmentGitHubDeviceFlow.Code?
    @State private var status = "使用 GitHub CLI 的公开 OAuth 设备码流程。授权 repo 和 workflow，凭据仅写入原生钥匙串。"
    @State private var running = false
    @State private var loginTask: Task<Void, Never>?
    @State private var attempt = UUID()
    var body: some View {
        Form {
            Section("GitHub 设备码") {
                Text(status)
                if let code {
                    Text(code.userCode).font(.title.monospaced()).textSelection(.enabled)
                    Button("复制验证码并打开 GitHub") {
                        UIPasteboard.general.string = code.userCode
                        UIApplication.shared.open(code.verificationURL)
                    }
                    Text("请只在 GitHub 授权页输入上方验证码；密钥不会展示在这里。").font(.caption).foregroundColor(.secondary)
                }
                if running { ProgressView("等待授权…") }
                Button(running ? "取消登录" : "开始 / 重新登录") {
                    if running { cancel() } else { start() }
                }
            }
        }
        .navigationTitle("GitHub 登录")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { cancel(); dismiss() } } }
        .onDisappear { cancel() }
    }
    private func cancel() {
        attempt = UUID(); loginTask?.cancel(); loginTask = nil; running = false; code = nil
    }
    private func start() {
        cancel()
        running = true
        let current = attempt
        loginTask = Task { @MainActor in
            do {
                let flow = DevelopmentGitHubDeviceFlow.live
                let issued = try await flow.requestCode()
                try Task.checkCancellation()
                guard attempt == current else { return }
                code = issued
                status = "在 GitHub 页面批准 GitHub CLI 后，此页自动完成。"
                let token = try await flow.token(for: issued)
                try Task.checkCancellation()
                let username = try await flow.login(token: token)
                try Task.checkCancellation()
                _ = try await DevelopmentAPI.send(GitCredentialSetRequest(host: "github.com", username: username, token: token))
                guard attempt == current else { return }
                code = nil; status = "GitHub 凭据已安全保存。关闭后可继续创建、关联或发布软件源。"; running = false
            } catch is CancellationError {
                if attempt == current { code = nil; running = false; status = "已取消。" }
            } catch {
                if attempt == current {
                    code = nil; running = false
                    // Deliberately do not render token exchange response bodies or credential errors.
                    status = "登录未完成。授权可能已拒绝或过期、网络不可用，或钥匙串写入未获批准。请重新登录；可在 Git 设置刷新查看是否已保存。"
                }
            }
        }
    }
}
