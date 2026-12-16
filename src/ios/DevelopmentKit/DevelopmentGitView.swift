// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Foundation
import ApelinCore
import ApelinProtocol

private struct DevelopmentGitCommand: Identifiable {
    let id: String
    let title: String
    let fields: [String]
    let required: Set<String>
    let mutates: Bool
    init(_ id: String, _ title: String, _ fields: [String] = [], required: Set<String> = [], mutates: Bool = false) {
        self.id = id; self.title = title; self.fields = fields; self.required = required; self.mutates = mutates
    }
    static let all: [Self] = [
        .init("gitStatus", "工作区状态"), .init("gitDiff", "查看差异", ["path"]),
        .init("gitStage", "暂存文件", ["paths"], required: ["paths"], mutates: true),
        .init("gitUnstage", "撤销暂存", ["paths"], required: ["paths"], mutates: true),
        .init("gitCommit", "提交", ["message"], required: ["message"], mutates: true),
        .init("gitInit", "初始化 Git", mutates: true),
        .init("gitClone", "克隆为新项目", ["url", "branch", "projectName"], required: ["url", "branch", "projectName"], mutates: true),
        .init("gitCloneInto", "导入空工作区", ["url", "branch"], required: ["url"], mutates: true),
        .init("gitFetch", "获取远端", ["remote", "branch"]),
        .init("gitPull", "拉取（仅快进）", ["remote"], mutates: true),
        .init("gitPush", "推送 / 带租约强推", ["remote", "branch", "url"], mutates: true),
        .init("gitRemoteList", "远端列表"),
        .init("gitRemoteSet", "新增 / 修改远端", ["name", "url"], required: ["name", "url"], mutates: true),
        .init("gitRemoteRemove", "移除远端", ["name"], required: ["name"], mutates: true),
        .init("gitRepositoryCreate", "创建 GitHub 仓库", ["name", "owner", "description"], required: ["name"], mutates: true),
        .init("gitIssueCreate", "创建 GitHub Issue", ["repository", "title", "body"], required: ["repository", "title", "body"], mutates: true),
        .init("gitSquash", "压缩最近提交", ["base", "count", "message"], mutates: true),
        .init("gitResetPreview", "预览远端覆盖", ["remote", "branch"], required: ["remote"]),
        .init("gitResetToRemote", "以远端覆盖（先预览）", ["remote", "branch"], required: ["remote"], mutates: true)
    ]
}

@MainActor struct DevelopmentGitView: View {
    let projectID: String
    var body: some View {
        List {
            Section {
                Text(projectID).font(.caption.monospaced()).textSelection(.enabled)
                NavigationLink("Git 作者、GitHub及其他主机凭据") { DevelopmentGitSettingsView() }
            }
            Section("Git 原生操作") {
                ForEach(DevelopmentGitCommand.all) { command in
                    NavigationLink(command.title) { DevelopmentGitCommandView(projectID: projectID, command: command) }
                }
            }
            Section {
                Text("所有操作经 DevelopmentAPI 与运行时审批，不调用独立 shell。HTTPS 凭据只存原生钥匙串。拉取不自动合并或变基。强推与远端覆盖必须绑定新预览。").font(.caption).foregroundColor(.secondary)
            }
        }.navigationTitle("Git")
    }
}

@MainActor private struct DevelopmentGitCommandView: View {
    let projectID: String
    let command: DevelopmentGitCommand
    @State private var values: [String: String] = [:]
    @State private var staged = false
    @State private var allFiles = false
    @State private var force = false
    @State private var visibility = "private"
    @State private var busy = false
    @State private var output = ""
    @State private var failure: String?
    @State private var handle: TaskHandle?
    @State private var showTask = false
    @State private var previewKind: String?
    @State private var prepared: [String: Any]?
    @State private var pending: [String: Any]?
    @State private var confirm = false

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0; prepared = nil })
    }
    private var needsPreview: Bool { command.id == "gitResetToRemote" || command.id == "gitSquash" || (command.id == "gitPush" && force) }
    private var valid: Bool {
        command.required.allSatisfy { !(values[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && (!force || command.id != "gitPush" || !(values["branch"] ?? "").isEmpty)
    }
    var body: some View {
        Form {
            Section("参数（空的可选项使用原生默认值）") {
                ForEach(command.fields, id: \.self) { key in
                    if ["paths", "body", "message"].contains(key) {
                        VStack(alignment: .leading) {
                            Text(label(key)).font(.caption).foregroundColor(.secondary)
                            TextEditor(text: binding(key)).frame(minHeight: 88)
                        }
                    } else {
                        TextField(label(key), text: binding(key)).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                    }
                }
                if command.id == "gitDiff" { Toggle("暂存区相对 HEAD", isOn: $staged) }
                if command.id == "gitCommit" { Toggle("先暂存所有未忽略的变更", isOn: $allFiles) }
                if command.id == "gitPush" {
                    Toggle("使用带租约强推", isOn: $force).onChange(of: force) { _ in prepared = nil }
                    if force { Text("必须填写本地分支；先获取并核对远端即将丢失的提交。租约变化时必须重新预览和批准。").font(.caption).foregroundColor(.orange) }
                }
                if command.id == "gitRepositoryCreate" {
                    Picker("可见性", selection: $visibility) { Text("私有").tag("private"); Text("公开").tag("public") }
                }
                if command.id == "gitSquash" { Text("base 与 count 二选一。预览不读取 message；执行仍需非空提交说明。不会自动推送。").font(.caption) }
            }.disabled(busy)
            Section {
                if needsPreview {
                    Button("读取最新预览") { Task { await preview() } }.disabled(busy || !valid)
                    if let prepared {
                        Text(DevelopmentGitJSON.textObject(prepared)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Button(needsPreview ? "确认预览并执行" : "执行 \(command.title)", role: command.id == "gitResetToRemote" ? .destructive : nil) { prepareSubmission() }
                    .disabled(busy || !valid || (needsPreview && prepared == nil))
                if busy { ProgressView() }
                if let failure { Text(failure).foregroundColor(.red).textSelection(.enabled) }
                if !output.isEmpty { Text(output).font(.caption.monospaced()).textSelection(.enabled) }
                if handle != nil { Button("打开任务 / 重新连接") { showTask = true } }
            }
        }
        .navigationTitle(command.title)
        .onAppear { if values.isEmpty { values = ["remote": "origin", "count": "2"] } }
        .sheet(isPresented: $showTask) {
            if let handle {
                MinisNavigationStack {
                    DevelopmentGitTaskView(handle: handle) { result, _ in
                        output = DevelopmentGitJSON.text(result)
                        if previewKind != nil, let result, let data = try? JSONCoding.encode(result),
                           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            prepared = previewKind == "force" ? object["comparison"] as? [String: Any] : object
                        }
                    }
                }
            }
        }
        .confirmationDialog("确认执行 \(command.title)？", isPresented: $confirm, titleVisibility: .visible) {
            Button("执行", role: .destructive) { if let pending { Task { await send(command.id, pending) } } }
        } message: { Text("\(projectID)\n\(DevelopmentGitJSON.textObject(pending ?? [:]))\n运行时仍会进行独立审批及状态复核。") }
    }

    private func basePayload() -> [String: Any] {
        var payload: [String: Any] = command.id == "gitClone" || command.id == "gitRepositoryCreate" || command.id == "gitIssueCreate" ? [:] : ["projectID": projectID]
        for key in command.fields {
            let value = (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if key == "paths" { payload[key] = value.split(separator: "\n").map(String.init) }
            else if key == "count" { if let count = Int(value), count > 0 { payload[key] = count } }
            else { payload[key] = value }
        }
        if command.id == "gitDiff" { payload["staged"] = staged }
        if command.id == "gitCommit" { payload["all"] = allFiles }
        if command.id == "gitRepositoryCreate" { payload["visibility"] = visibility }
        return payload
    }
    private func prepareSubmission() {
        var payload = basePayload()
        if command.id == "gitSquash" {
            guard let prepared, let base = prepared["base"] as? String,
                  let head = prepared["previousHead"] as? String,
                  let message = values["message"], !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                failure = "先读取预览，并填写提交说明。"; return
            }
            payload = ["projectID": projectID, "base": base, "expectedHead": head, "message": message, "preview": false]
        } else if command.id == "gitResetToRemote" {
            guard let prepared, let remote = prepared["remote"] as? String,
                  let branch = prepared["branch"] as? String, let commit = prepared["remoteCommit"] as? String,
                  let url = prepared["url"] as? String else { failure = "必须重新读取覆盖预览。"; return }
            payload = ["projectID": projectID, "remote": remote, "branch": branch,
                       "expectedRemoteCommit": commit, "expectedURL": url]
            if let head = prepared["head"] as? String { payload["expectedHead"] = head }
        } else if command.id == "gitPush" && force {
            guard let prepared, let remote = prepared["remote"] as? String,
                  let local = prepared["local"] as? String else { failure = "远端无目标分支或预览不完整；使用普通推送。"; return }
            payload["forceWithLease"] = ["expectedCommit": remote, "localCommit": local]
        }
        pending = payload
        if command.mutates { confirm = true } else { Task { await send(command.id, payload) } }
    }
    private func preview() async {
        prepared = nil
        var payload = basePayload()
        if command.id == "gitSquash" {
            payload.removeValue(forKey: "message")
            if payload["base"] != nil { payload.removeValue(forKey: "count") }
            guard payload["base"] != nil || payload["count"] != nil else { failure = "填写 base 或正整数 count。"; return }
            payload["preview"] = true
            previewKind = "squash"
            await send("gitSquash", payload, preview: true)
        } else if command.id == "gitResetToRemote" {
            previewKind = "reset"
            await send("gitResetPreview", payload, preview: true)
        } else {
            payload.removeValue(forKey: "url")
            previewKind = "force"
            await send("gitFetch", payload, preview: true)
        }
    }
    private func send(_ operation: String, _ payload: [String: Any], preview: Bool = false) async {
        guard !busy else { return }
        busy = true; failure = nil
        if !preview { previewKind = nil }
        defer { busy = false; pending = nil }
        do {
            if let address = payload["url"] as? String {
                guard let url = URLComponents(string: address), url.scheme?.lowercased() == "https",
                      url.host != nil, url.user == nil, url.password == nil else {
                    failure = "仓库地址必须为不含用户名或密钥的 HTTPS URL；请在 Git 设置保存凭据。"; return
                }
            }
            let value = try await DevelopmentAPI.sendRaw(operation: operation, payload: payload)
            output = DevelopmentGitJSON.textObject(value)
            if let data = try? JSONSerialization.data(withJSONObject: value), let task = try? JSONCoding.decode(TaskHandle.self, from: data) {
                handle = task; showTask = true
            } else if preview { prepared = value }
            if !preview { prepared = nil }
        } catch { failure = DevelopmentGitJSON.error(error) }
    }
    private func label(_ key: String) -> String {
        ["path": "文件（可选，相对项目）", "paths": "文件路径，每行一项（相对项目）", "url": "HTTPS 仓库地址（不含凭据）",
         "branch": "分支（可选项留空取原生默认）", "projectName": "新项目文件夹名", "remote": "远端名称",
         "name": "名称", "message": "提交说明", "owner": "组织（可选）", "description": "描述（可选）",
         "repository": "GitHub owner/name", "title": "Issue 标题", "body": "Issue 正文", "base": "保留的基底提交（预览可缩写）",
         "count": "最近提交数（未填 base 时）"][key] ?? key
    }
}
