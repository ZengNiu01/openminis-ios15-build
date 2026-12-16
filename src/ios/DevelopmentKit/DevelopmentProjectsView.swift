// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentProjectsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var workspace = DevelopmentWorkspaceStore.shared
    @State private var creating = false
    @State private var openCreatedChat = false
    @State private var projectToDelete: DevelopmentProject?
    @State private var deletionProblem: String?
    var body: some View {
        List {
            Button {
                workspace.select(nil); dismiss()
            } label: { HStack { Label("通用聊天", systemImage: "bubble.left.and.bubble.right"); Spacer(); if workspace.selectedProjectID == nil { Image(systemName: "checkmark") } }.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            ForEach(["工作区", "应用", "插件", "命令行工具", "偏好设置"], id: \.self) { category in
                let projects = workspace.projects.filter { $0.category == category }
                if !projects.isEmpty {
                    Section(category) {
                        ForEach(projects) { project in
                            Button { workspace.select(project.id); dismiss() } label: {
                                HStack {
                                    Label(project.title, systemImage: project.symbol)
                                    Spacer()
                                    if workspace.deletingProjectIDs.contains(project.id) { ProgressView() }
                                    else if project.id == workspace.selectedProjectID { Image(systemName: "checkmark") }
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(workspace.deletingProjectIDs.contains(project.id))
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { projectToDelete = project } label: { Label("删除", systemImage: "trash") }
                                    .disabled(workspace.deletingProjectIDs.contains(project.id))
                            }
                            .contextMenu {
                                Button(role: .destructive) { projectToDelete = project } label: { Label("删除项目和源文件…", systemImage: "trash") }
                                    .disabled(workspace.deletingProjectIDs.contains(project.id))
                            }
                        }
                    }
                }
            }
            if let deletionProblem { Section("删除未完成") { Text(deletionProblem).font(.caption).foregroundColor(.red).textSelection(.enabled) } }
            if workspace.loading { ProgressView("读取原生项目…") }
            if let error = workspace.error { Section { Text(error).font(.caption).foregroundColor(.red); Button("重新读取") { Task { await workspace.reload() } } } }
            if workspace.projects.isEmpty && !workspace.loading { Text("尚无原生项目，点右上角 ＋ 创建。").foregroundColor(.secondary) }
        }
        .navigationTitle("项目")
        .modifier(DevelopmentProjectDeleteConfirmation(project: $projectToDelete) { project in
            Task { @MainActor in
                deletionProblem = nil
                do { try await workspace.deleteProject(project) }
                catch { deletionProblem = error.localizedDescription }
            }
        })
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            ToolbarItem(placement: .primaryAction) { Button { creating = true } label: { Image(systemName: "plus").accessibilityLabel("新建项目") } }
        }
        .sheet(isPresented: $creating) { MinisNavigationStack { DevelopmentNewProjectView(onCreated: { project, prompt in
            DevelopmentWorkspaceStore.shared.queueFirstPrompt(prompt, projectID: project.id)
            openCreatedChat = true
            dismiss()
        }) } }
        .onDisappear {
            if openCreatedChat {
                openCreatedChat = false
                NotificationCenter.default.post(name: .newChatRequested, object: nil)
            }
        }
        .task { await workspace.reload() }
        .refreshable { await workspace.reload() }
    }
}

/// One explicit destructive choice, shared by the picker and development details.
@MainActor private struct DevelopmentProjectDeleteConfirmation: ViewModifier {
    @Binding var project: DevelopmentProject?
    let delete: (DevelopmentProject) -> Void
    func body(content: Content) -> some View {
        content.confirmationDialog("永久删除项目？", isPresented: Binding(
            get: { project != nil }, set: { if !$0 { project = nil } }
        ), titleVisibility: .visible, presenting: project) { target in
            Button("删除项目、源文件及关联聊天", role: .destructive) {
                project = nil
                delete(target)
            }
            Button("取消", role: .cancel) { project = nil }
        } message: { target in
            Text("将永久删除“\(target.title)”（\(target.name)）的全部源文件、项目自定义指令及关联聊天（含子会话和会话文件），并停止这些聊天的任务。无法撤销。原生引擎若无法安全关闭项目会话，将拒绝删除并保留记录。")
        }
    }
}

@MainActor struct DevelopmentProjectView: View {
    let project: DevelopmentProject
    @ObservedObject private var tasks = DevelopmentTaskStore.shared
    @ObservedObject private var workspace = DevelopmentWorkspaceStore.shared
    @State private var configuration = "debug"
    @State private var bootstrap = "device"
    @State private var busy = false
    @State private var problem: String?
    @State private var check: ProjectCheckResponse?
    @State private var task: DevelopmentSavedTask?
    @State private var newTitle = ""
    @State private var projectToDelete: DevelopmentProject?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section("项目") {
                Text(project.title).font(.headline)
                Text(project.name).font(.caption).foregroundColor(.secondary)
                Button("将聊天切换至此项目") { workspace.select(project.id) }
                NavigationLink { DevelopmentFileTreeView(project: project) } label: { Label("项目文件与代码编辑", systemImage: "doc.text") }
                NavigationLink("项目配置 apelin-project.json") { DevelopmentFileEditorView(project: project, path: "apelin-project.json") }
                Button("用 Fila 打开") { openInFila() }
                NavigationLink("项目自定义指令") { DevelopmentNativeSettingsInstructionsView(projectID: project.id) }
            }
            Section("检查与构建") {
                Picker("配置", selection: $configuration) { Text("Debug").tag("debug"); Text("Release").tag("release") }
                Picker("构建目标", selection: $bootstrap) { Text("当前设备").tag("device"); Text("RootHide").tag("roothide"); Text("Rootless").tag("rootless") }
                Button("检查项目和环境") { Task { await checkProject() } }.disabled(busy)
                Button("构建、签名并打包…") { Task { await build() } }.disabled(busy)
                if busy { ProgressView("等待原生引擎…") }
                if let check {
                    Text(check.passed ? "检查通过" : "检查未通过").foregroundColor(check.passed ? .primary : .red)
                    ForEach(Array(check.diagnostics.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading) { Text(item.message); if let file = item.file { Text("\(file):\(item.line ?? 0)").font(.caption) } }.foregroundColor(item.severity == .error ? .red : .secondary)
                    }
                }
            }
            Section("开发与发布") {
                NavigationLink { DevelopmentGitView(projectID: project.id) } label: { Label("Git 仓库", systemImage: "point.3.connected.trianglepath.dotted") }
                NavigationLink { DevelopmentDistributionView(projectID: project.id) } label: { Label("构建分发 / 发布软件源", systemImage: "shippingbox") }
                NavigationLink { DevelopmentNativeTerminalView(projectID: project.id) } label: { Label("原生终端", systemImage: "terminal") }
                NavigationLink("SDK 与工具链") { DevelopmentEnvironmentView() }
                NavigationLink("崩溃与运行诊断") { DevelopmentDiagnosticsView(projectID: project.id) }
                NavigationLink("导出 / 导入项目") { DevelopmentProjectTransferView(project: project) }
            }
            Section("本项目任务历史") {
                ForEach(tasks.tasks.filter { $0.projectID == project.id }) { saved in NavigationLink(saved.title) { DevelopmentTaskView(task: saved) } }
            }
            Section("项目管理") {
                TextField("项目显示名称", text: $newTitle)
                Button("重命名显示名称") { Task { await rename() } }.disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                Button("删除项目和源文件…", role: .destructive) { projectToDelete = project }.disabled(busy || workspace.deletingProjectIDs.contains(project.id))
            }
            if let problem { Section("操作结果") { Text(problem).foregroundColor(.red).textSelection(.enabled) } }
        }
        .navigationTitle(project.title)
        .sheet(item: $task) { saved in MinisNavigationStack { DevelopmentTaskView(task: saved) } }
        .modifier(DevelopmentProjectDeleteConfirmation(project: $projectToDelete) { _ in Task { await remove() } })
    }
    private func checkProject() async {
        busy = true; defer { busy = false }
        do { check = try await DevelopmentAPI.send(ProjectCheckRequest(projectID: project.id, bootstrap: BuildBootstrap(rawValue: bootstrap))); problem = nil } catch { problem = error.localizedDescription }
    }
    private func build() async {
        busy = true; defer { busy = false }
        do {
            let handle = try await DevelopmentAPI.send(BuildStartRequest(projectID: project.id, configuration: BuildConfiguration(rawValue: configuration) ?? .debug, bootstrap: BuildBootstrap(rawValue: bootstrap)))
            task = tasks.add(handle, title: "构建 \(project.title)", projectID: project.id)
            problem = nil
        } catch { problem = error.localizedDescription }
    }
    private func rename() async {
        busy = true; defer { busy = false }
        do { _ = try await DevelopmentAPI.send(ProjectRenameRequest(projectID: project.id, displayName: newTitle)); await workspace.reload(); problem = nil } catch { problem = error.localizedDescription }
    }
    private func remove() async {
        busy = true; defer { busy = false }
        do {
            try await workspace.deleteProject(project)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
    private func openInFila() {
        var components = URLComponents(); components.scheme = "fila"; components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: project.path), URLQueryItem(name: "tab", value: "new")]
        guard let url = components.url else { return }
        UIApplication.shared.open(url, options: [:]) { opened in
            if !opened { Task { @MainActor in problem = "Fila 未安装或其 URL scheme 未启用。" } }
        }
    }
}
