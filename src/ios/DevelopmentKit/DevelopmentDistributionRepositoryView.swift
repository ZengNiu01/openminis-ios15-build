// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Foundation
import UIKit
import ApelinProtocol

@MainActor struct DevelopmentDistributionRepositoryView: View {
    @State private var listing: DistributionRepositoryListResponse?
    @State private var name = "packages"
    @State private var owner = ""
    @State private var description = ""
    @State private var fullName = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var handle: TaskHandle?
    @State private var showTask = false
    @State private var pending: DevelopmentDistributionRepositoryAction?
    @State private var confirmation = false
    var body: some View {
        Form {
            Section("GitHub") {
                NavigationLink("登录 / 配置 GitHub 凭据") { DevelopmentGitSettingsView() }
                Text(listing?.account == nil ? "未读取到 GitHub 登录" : "已保存 GitHub 认证")
                Button("读取账号可发布仓库与组织") { Task { await load(network: true) } }.disabled(busy)
            }
            if let linked = listing?.linked {
                Section("关联的软件源") {
                    Text(linked.fullName)
                    Text(linked.sourceURL).font(.caption).textSelection(.enabled)
                    Button("复制软件源地址") { UIPasteboard.general.string = linked.sourceURL }
                    if let url = URL(string: linked.url) { Link("在 GitHub 打开", destination: url) }
                    if let url = URL(string: linked.sourceURL) { MinisShareLink("分享源地址", item: url) }
                    NavigationLink("软件源二维码卡片") { DevelopmentDistributionRepositoryCardView(repository: linked) }
                    Button("更新仓库模板…", role: .destructive) { ask(.link(linked.fullName, true)) }.disabled(busy)
                    Button("取消关联…", role: .destructive) { ask(.unlink(linked.fullName)) }.disabled(busy)
                    Text("更新会覆盖首页、README、图标、Pages workflow 和索引脚本；不会修改包、depiction 或 banner。取消关联不删除项目和远端仓库。").font(.caption).foregroundColor(.secondary)
                }
            }
            Section("新建公开 APT 发布源") {
                TextField("仓库名", text: $name).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                TextField("组织（可选，空为当前账号）", text: $owner).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                if let organizations = listing?.organizations, !organizations.isEmpty {
                    Picker("所属账号 / 组织", selection: $owner) {
                        Text("当前账号").tag("")
                        ForEach(organizations, id: \.self) { Text($0).tag($0) }
                    }
                }
                TextField("描述（可选）", text: $description)
                Button("创建、推送并启用 GitHub Pages…") { ask(.create(name, owner, description)) }
                    .disabled(busy || listing?.account == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Section("关联已有仓库") {
                TextField("owner/name", text: $fullName).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                Button("关联输入的仓库…") { ask(.link(fullName, false)) }.disabled(busy || fullName.split(separator: "/").count != 2)
                if let listing {
                    ForEach(listing.repositories, id: \.fullName) { repository in
                        Button { ask(.link(repository.fullName, false)) } label: {
                            VStack(alignment: .leading) {
                                Text(repository.fullName)
                                Text(repository.isPrivate ? "私有；GitHub Pages 可能需要付费权限" : "公开").font(.caption).foregroundColor(.secondary)
                                if let description = repository.description { Text(description).font(.caption).foregroundColor(.secondary) }
                            }
                        }.disabled(busy)
                    }
                }
                Text("关联会克隆或复用工作区、仅补缺失的模板文件，提交推送并启用 Pages。不会覆盖已有模板内容。读到任务句柄不代表网站已部署。").font(.caption).foregroundColor(.secondary)
            }
            if busy { ProgressView("等待原生响应…") }
            if let failure { Section("原生结果 / 错误") { Text(failure).foregroundColor(.red).textSelection(.enabled) } }
            if handle != nil { Button("查看 / 重新连接最近任务") { showTask = true } }
        }
        .navigationTitle("软件源发布设置")
        .task { await load(network: false) }
        .sheet(isPresented: $showTask, onDismiss: { Task { await load(network: false) } }) {
            if let handle { MinisNavigationStack { DevelopmentGitTaskView(handle: handle) } }
        }
        .confirmationDialog(pending?.title ?? "确认", isPresented: $confirmation, titleVisibility: .visible) {
            Button("继续", role: .destructive) { if let pending { Task { await perform(pending) } } }
        } message: { Text(pending?.detail ?? "") }
    }
    private func ask(_ action: DevelopmentDistributionRepositoryAction) { pending = action; confirmation = true }
    private func load(network: Bool) async {
        guard !busy else { return }; busy = true; failure = nil; defer { busy = false }
        do { listing = try await DevelopmentAPI.send(DistributionRepositoryListRequest(repositories: network)) }
        catch { failure = DevelopmentGitJSON.error(error) }
    }
    private func perform(_ action: DevelopmentDistributionRepositoryAction) async {
        guard !busy else { return }; busy = true; failure = nil
        defer { busy = false; pending = nil }
        do {
            switch action {
            case let .create(name, owner, description):
                handle = try await DevelopmentAPI.send(DistributionRepositoryCreateRequest(name: name.trimmingCharacters(in: .whitespacesAndNewlines), description: description.isEmpty ? nil : description, owner: owner.isEmpty ? nil : owner))
            case let .link(fullName, overwrite):
                handle = try await DevelopmentAPI.send(DistributionRepositoryLinkRequest(fullName: fullName.trimmingCharacters(in: .whitespacesAndNewlines), overwrite: overwrite))
            case .unlink:
                _ = try await DevelopmentAPI.send(DistributionRepositoryUnlinkRequest())
                listing = try await DevelopmentAPI.send(DistributionRepositoryListRequest(repositories: false))
                return
            }
            showTask = true
        } catch { failure = DevelopmentGitJSON.error(error) }
    }
}

private enum DevelopmentDistributionRepositoryAction {
    case create(String, String, String)
    case link(String, Bool)
    case unlink(String)
    var title: String {
        switch self {
        case .create: return "创建公开软件源仓库？"
        case let .link(_, overwrite): return overwrite ? "覆盖更新仓库模板？" : "关联此发布仓库？"
        case .unlink: return "取消软件源关联？"
        }
    }
    var detail: String {
        switch self {
        case let .create(name, owner, _): return "\(owner.isEmpty ? "当前账号" : owner)/\(name)\n将创建公开仓库、模板项目、提交推送并启用 GitHub Pages。运行时仍须批准。"
        case let .link(name, overwrite): return name + (overwrite ? "\n会覆盖首页、README、图标、Pages workflow 和索引脚本中的用户改动。包、depiction 和 banner 不变。" : "\n会克隆、补缺模板、提交推送并启用 Pages；不会覆盖已有文件。")
        case let .unlink(name): return "\(name)\n只删除本机关联，不删除 GitHub 仓库或其工作区项目。"
        }
    }
}
