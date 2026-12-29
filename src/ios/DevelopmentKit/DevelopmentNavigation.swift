// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinProtocol

@MainActor struct DevelopmentFloatingActions: View {
    var fabOnLeft: Bool = false
    @ObservedObject private var workspace = DevelopmentWorkspaceStore.shared
    @ObservedObject private var badges = SessionBadgeStore.shared
    @ObservedObject private var activity = SidebarActivityState.shared
    @State private var allProjects = false
    @State private var creating = false
    var body: some View {
        GeometryReader { geometry in
            // Outer FABs: 16pt inset, 56pt diameter. Place each companion
            // 4pt inward from its neighbor, using the same circle renderer.
            let companionCenter: CGFloat = 16 + 56 + 4 + 28
            Menu {
                Button { NotificationCenter.default.post(name: .newChatRequested, object: nil) } label: { Label("新建聊天", systemImage: "square.and.pencil") }
                Button { creating = true } label: { Label("新建项目", systemImage: "folder.badge.plus") }
            } label: {
                ContentView.fabCircleSurface(tint: nil,
                    fallbackFill: Color(UIColor.secondarySystemBackground), fallbackShadowOpacity: 0.15) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color(UIColor.label))
                }
                .frame(width: 56, height: 56)
                .accessibilityLabel("新建聊天或项目")
            }
            .position(x: fabOnLeft ? geometry.size.width - companionCenter : companionCenter, y: 28)
            Menu {
                projectButton(nil, title: "通用聊天", symbol: "bubble.left.and.bubble.right")
                let recent = Array(workspace.recentProjects.prefix(5))
                ForEach(recent) { project in projectButton(project.id, title: project.title, symbol: project.symbol) }
                if let current = workspace.selectedProject, !recent.contains(where: { $0.id == current.id }) { projectButton(current.id, title: current.title, symbol: current.symbol) }
                let rest = workspace.recentProjects.filter { candidate in !recent.contains { $0.id == candidate.id } && candidate.id != workspace.selectedProjectID }
                if !rest.isEmpty { Menu("更多项目") { ForEach(rest) { project in projectButton(project.id, title: project.title, symbol: project.symbol) } } }
                Divider()
                Button("所有项目…") { allProjects = true }
            } label: {
                ContentView.fabCircleSurface(tint: nil,
                    fallbackFill: Color(UIColor.secondarySystemBackground), fallbackShadowOpacity: 0.15) {
                    DevelopmentProjectSwitchIcon(project: workspace.selectedProject)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color(UIColor.label))
                }
                .frame(width: 56, height: 56)
                .accessibilityLabel("切换项目：" + (workspace.selectedProject?.title ?? "通用聊天"))
            }
            .modifier(DevelopmentProjectMenuOrder())
            .position(x: fabOnLeft ? companionCenter : geometry.size.width - companionCenter, y: 28)
        }
        .frame(height: 56)
        .sheet(isPresented: $allProjects) { MinisNavigationStack { DevelopmentProjectsView() } }
        .sheet(isPresented: $creating) { MinisNavigationStack { DevelopmentNewProjectView(onCreated: { project, prompt in
            workspace.queueFirstPrompt(prompt, projectID: project.id)
            NotificationCenter.default.post(name: .newChatRequested, object: nil)
        }) } }
        .task {
            while !Task.isCancelled {
                await workspace.reload(silently: true)
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
            }
        }
    }
    private func projectButton(_ id: String?, title: String, symbol: String) -> some View {
        let count = workspace.unreadCount(projectID: id, unread: badges.unreadSessionIds, working: activity.resolvedBusySessionIds)
        return Button { workspace.select(id) } label: {
            Label((workspace.selectedProjectID == id ? "✓ " : "") + title + (count > 0 ? " · \(count)" : ""), systemImage: symbol)
        }
    }
}

/// Bottom-edge menus otherwise adapt their visual order to proximity.
/// Keep General Chat first and All Projects last regardless of popup direction.
@MainActor private struct DevelopmentProjectMenuOrder: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *) { content.menuOrder(.fixed) }
        else { content } // iOS 15 retains its system menu ordering behavior.
    }
}

extension Notification.Name {
    static let developmentProjectListRequested = Notification.Name("minis.developmentProjectListRequested")
    static let developmentChatAction = Notification.Name("minis.developmentChatAction")
}

@MainActor struct DevelopmentChatActionsModifier: ViewModifier {
    let vm: AIChatViewModel
    let sessionID: String?
    let draftID: String?
    @State private var route: String?
    @State private var routeProject: DevelopmentProject?
    @State private var routeSessionID: String?
    @State private var routeGeneration = UUID()
    @State private var showing = false
    @State private var routeLoading = false
    @State private var routeLoadError: String?
    @State private var routeProblem: String?
    @ObservedObject private var workspace = DevelopmentWorkspaceStore.shared
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .developmentChatAction).receive(on: RunLoop.main)) { note in
                guard let info = note.userInfo as? [String: String], info["sessionID"] == (vm.sessionId ?? vm.draftId ?? "") else { return }
                guard !showing else { return }
                let requested = info["route"] ?? "rename"
                let sid = vm.sessionId ?? vm.draftId ?? ""
                let generation = UUID()
                routeGeneration = generation
                if requested != "fila" {
                    route = requested
                    routeProject = nil
                    routeSessionID = sid
                    routeLoading = true
                    routeLoadError = nil
                    showing = true
                }
                Task { @MainActor in
                    await workspace.reload()
                    guard routeGeneration == generation, sid == (vm.sessionId ?? vm.draftId ?? "") else { return }
                    let project = workspace.project(for: sid)
                    routeProject = project
                    routeSessionID = sid
                    if requested == "fila" {
                        let root = project?.path ?? AIChatViewModel.minisPersistentBase.appendingPathComponent(sid, isDirectory: true).appendingPathComponent("workspace", isDirectory: true).resolvingSymlinksInPath().path
                        var url = URLComponents(); url.scheme = "fila"; url.host = "open"
                        url.queryItems = [URLQueryItem(name: "path", value: root), URLQueryItem(name: "tab", value: "new")]
                        guard let target = url.url else { return }
                        UIApplication.shared.open(target, options: [:]) { ok in if !ok { Task { @MainActor in routeProblem = "Fila 未安装或未能打开当前会话目录。" } } }
                        return
                    }
                    routeLoadError = workspace.error
                    routeLoading = false
                }
            }
            .onAppear {
                if let draft = draftID, sessionID == nil {
                    workspace.freezeDraft(draft)
                    if vm.inputText.isEmpty, let prompt = workspace.takeFirstPrompt(for: draft) {
                        vm.inputText = prompt
                        // Creation explicitly requested repository import; the real Git operation still asks its own approval.
                        DispatchQueue.main.async {
                            vm.draftId = draft
                            vm.send()
                        }
                    }
                }
            }
            .alert("打开失败", isPresented: Binding(get: { routeProblem != nil }, set: { if !$0 { routeProblem = nil } })) { Button("确定") { routeProblem = nil } } message: { Text(routeProblem ?? "") }
            .sheet(isPresented: $showing, onDismiss: {
                routeGeneration = UUID()
                routeLoading = false
            }) {
                MinisNavigationStack {
                    if routeLoading {
                        VStack(spacing: 16) {
                            ProgressView("正在读取项目…")
                            Button("关闭") {
                                routeGeneration = UUID()
                                showing = false
                            }
                        }
                        .padding()
                        .navigationTitle("读取项目")
                    } else if let error = routeLoadError, routeProject == nil {
                        VStack(spacing: 16) {
                            Text("项目读取失败，尚不能确认目标是否存在。")
                            Text(error).font(.caption).textSelection(.enabled)
                            Button("关闭") { showing = false }
                        }.padding().navigationTitle("项目读取失败")
                    } else if let project = routeProject {
                        Group {
                            switch route {
                            case "rename", "project": DevelopmentProjectRenameSheet(project: project, sessionID: routeSessionID)
                            case "distribution": DevelopmentDistributionView(projectID: project.id)
                            case "git": DevelopmentGitView(projectID: project.id)
                            case "terminal": DevelopmentNativeTerminalView(projectID: project.id)
                            case "files": DevelopmentFileTreeView(project: project)
                            default: Text("此项目入口已移除，请关闭后重试。")
                            }
                        }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                (route != "rename" && route != "project")
                                    ? AnyView(Button("关闭") { showing = false })
                                    : AnyView(EmptyView())
                            }
                        }
                    } else if route == "rename" || route == "project" {
                        VStack(spacing: 16) {
                            Text("当前会话未绑定可用原生项目，暂无可重命名项目。")
                            Button("关闭") { showing = false }
                        }.padding().navigationTitle("项目重命名")
                    } else if route == "distribution" {
                        VStack(spacing: 16) {
                            Text("当前会话未绑定可用项目，暂无可分发的构建。")
                            Button("关闭") { showing = false }
                        }.padding().navigationTitle("构建分发")
                    } else {
                        DevelopmentChatProjectAssignmentView(sessionID: routeSessionID)
                    }
                }
            }
    }
}

@MainActor private struct DevelopmentChatProjectAssignmentView: View {
    let sessionID: String?
    @ObservedObject private var workspace = DevelopmentWorkspaceStore.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section { Text("当前聊天未绑定原生项目。选择项目后，本会话即使用该项目上下文；原有消息不移动到其他会话。") }
            ForEach(workspace.projects) { project in
                Button(project.title) {
                    if let sessionID { workspace.bind(sessionID: sessionID, projectID: project.id); workspace.select(project.id) }
                    dismiss()
                }.disabled(sessionID == nil)
            }
            NavigationLink("打开开发中心") { DevelopmentCenterView() }
        }.navigationTitle("绑定开发项目").task { await workspace.reload() }
    }
}


/// Direct native display-name edit; no project detail/build navigation.
@MainActor private struct DevelopmentProjectRenameSheet: View {
    let project: DevelopmentProject
    let sessionID: String?
    @ObservedObject private var workspace = DevelopmentWorkspaceStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var busy = false
    @State private var problem: String?
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        Form {
            Section("项目名称") {
                TextField("项目名称", text: $name).disabled(busy)
                Text("修改当前项目显示名称，保留项目ID、目录、Git和会话绑定。")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section {
                Button("保存") { Task { await save() } }
                    .disabled(busy || trimmed.isEmpty || trimmed == project.title)
                Button("取消") { dismiss() }.disabled(busy)
                if busy { ProgressView("正在重命名…") }
            }
            if let problem { Section("重命名失败") { Text(problem).foregroundColor(.red).textSelection(.enabled) } }
        }
        .navigationTitle("项目重命名")
        .interactiveDismissDisabled(busy)
        .onAppear { if name.isEmpty { name = project.title } }
    }
    private func save() async {
        guard !busy, !trimmed.isEmpty else { return }
        guard let sessionID, workspace.projectID(for: sessionID) == project.id else {
            problem = "会话项目已改变，未提交重命名；请关闭后重新打开。"; return
        }
        let title = trimmed
        busy = true
        defer { busy = false }
        do {
            _ = try await DevelopmentAPI.send(ProjectRenameRequest(projectID: project.id, displayName: title))
            await workspace.reload()
            if let error = workspace.error {
                problem = "重命名请求已完成，但列表刷新失败，请勿重复提交：" + error
                return
            }
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
