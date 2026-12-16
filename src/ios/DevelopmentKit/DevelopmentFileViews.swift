// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore

@MainActor struct DevelopmentFileTreeView: View {
    let project: DevelopmentProject
    var path = "."
    @State private var entries: [[String: Any]] = []
    @State private var loading = false
    @State private var problem: String?
    @State private var truncated = false
    @State private var newPath = ""
    @State private var creating = false
    var body: some View {
        List {
            Section(path == "." ? "项目根目录" : path) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    let name = entry["name"] as? String ?? ""
                    let target = path == "." ? name : path + "/" + name
                    if entry["kind"] as? String == "directory" {
                        NavigationLink { DevelopmentFileTreeView(project: project, path: target) } label: { Label(name, systemImage: "folder") }
                    } else if entry["kind"] as? String == "file" {
                        NavigationLink { DevelopmentFileEditorView(project: project, path: target) } label: {
                            HStack { Label(name, systemImage: "doc.text"); Spacer(); Text(ByteCountFormatter.string(fromByteCount: (entry["bytes"] as? NSNumber)?.int64Value ?? 0, countStyle: .file)).font(.caption).foregroundColor(.secondary) }
                        }
                    } else { Label(name + "（链接或特殊文件）", systemImage: "link").foregroundColor(.secondary) }
                }
                if entries.isEmpty && !loading { Text("目录为空").foregroundColor(.secondary) }
                if truncated { Text("本层超过 500 项，仅显示有界列表；请按子目录浏览。").font(.caption).foregroundColor(.secondary) }
            }
            Section("新建源文件") {
                TextField("例如 Sources/NewFile.swift", text: $newPath).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                Button("新建并编辑") { creating = true }.disabled(newPath.isEmpty || (try? DevelopmentProjectFiles.components(newPath)) == nil)
            }
            if loading { ProgressView("读取原生项目文件…") }
            if let problem { Text(problem).foregroundColor(.red); Button("重试") { Task { await load() } } }
        }
        .navigationTitle(path == "." ? project.title : URL(fileURLWithPath: path).lastPathComponent)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Fila") {
            var url = URLComponents(); url.scheme = "fila"; url.host = "open"
            url.queryItems = [URLQueryItem(name: "path", value: project.path + (path == "." ? "" : "/" + path)), URLQueryItem(name: "tab", value: "new")]
            if let target = url.url { UIApplication.shared.open(target, options: [:]) { opened in if !opened { Task { @MainActor in problem = "Fila 未安装或未能打开项目。" } } } }
        } } }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $creating, onDismiss: { Task { await load() } }) {
            MinisNavigationStack { DevelopmentFileEditorView(project: project, path: path == "." ? newPath : path + "/" + newPath, createNew: true) }
        }
    }
    private func load() async {
        guard !loading else { return }; loading = true; defer { loading = false }
        do {
            let reply = try await DevelopmentAPI.sendRaw(operation: "projectFileList", payload: ["projectName": project.name, "projectID": project.id, "path": path])
            entries = reply["entries"] as? [[String: Any]] ?? []; truncated = reply["truncated"] as? Bool ?? false; problem = nil
        } catch { problem = error.localizedDescription }
    }
}

@MainActor struct DevelopmentFileEditorView: View {
    let project: DevelopmentProject
    let path: String
    var createNew = false
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var original = ""
    @State private var digest: String?
    @State private var loaded = false
    @State private var saving = false
    @State private var problem: String?
    @State private var discard = false
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text(path).font(.caption).lineLimit(2); Spacer(); Text("UTF-8 · 最大 1 MiB").font(.caption2).foregroundColor(.secondary) }.padding(8)
            Divider()
            if let problem { Text(problem).font(.caption).foregroundColor(.red).textSelection(.enabled).padding(8) }
            if loaded { TextEditor(text: $text).font(.system(.body, design: .monospaced)).textInputAutocapitalization(.never).minisAutocorrectionDisabled().disabled(saving) }
            else { Spacer(); ProgressView("读取源文件…"); Button("重新读取") { Task { await load() } }; Spacer() }
        }
        .navigationTitle("代码编辑")
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("返回") { if text != original { discard = true } else { dismiss() } }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) { Button(saving ? "保存中…" : "保存") { Task { await save() } }.disabled(!loaded || saving || text.utf8.count > DevelopmentProjectFiles.maximumBytes) }
        }
        .confirmationDialog("尚有未保存修改", isPresented: $discard) { Button("放弃修改", role: .destructive) { dismiss() }; Button("保存") { Task { await save(); if problem == nil { dismiss() } } } }
        .interactiveDismissDisabled(text != original || saving)
        .task { await load() }
    }
    private func load() async {
        do {
            let reply = try await DevelopmentAPI.sendRaw(operation: "projectFileRead", payload: payload)
            guard let content = reply["text"] as? String else { throw MinisDevFailure(code: "binary_file", message: "此文件不是 UTF-8 文本，请通过文件分享工具处理。") }
            if createNew { throw MinisDevFailure(code: "file_exists", message: "目标文件已存在，请从文件列表打开，避免覆盖。") }
            text = content; original = content; digest = reply["sha256"] as? String; loaded = true; problem = nil
        } catch let error as MinisDevFailure {
            let errnoValue = error.details["errno"] as? Int
            if createNew && errnoValue == 2 { loaded = true; text = ""; original = ""; problem = nil }
            else { problem = error.localizedDescription }
        } catch { problem = error.localizedDescription }
    }
    private var payload: [String: Any] { ["projectName": project.name, "projectID": project.id, "path": path] }
    private func save() async {
        guard loaded, !saving else { return }; saving = true; defer { saving = false }
        do {
            var request = payload; request["text"] = text
            if let digest { request["expectedSHA256"] = digest } else { request["createOnly"] = true }
            let reply = try await DevelopmentAPI.sendRaw(operation: "projectFileWrite", payload: request)
            guard reply["committed"] as? Bool == true else { throw MinisDevFailure(code: "not_committed", message: "原生引擎未确认文件提交。") }
            digest = reply["sha256"] as? String; original = text; problem = nil
        } catch { problem = error.localizedDescription }
    }
}
