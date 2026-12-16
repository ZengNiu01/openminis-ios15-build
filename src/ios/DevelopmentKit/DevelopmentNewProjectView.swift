// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentNewProjectView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var workspace = DevelopmentWorkspaceStore.shared
    var onCreated: ((DevelopmentProject, String?) -> Void)? = nil
    @State private var extensions: [DevelopmentExtension] = []
    @State private var selectedID = "dev.openminis.devkit.workspace/empty"
    @State private var name = ""
    @State private var suggestion = ""
    @State private var repository = ""
    @State private var values: [String: String] = [:]
    @State private var catalogLoading = false
    @State private var working = false
    @State private var problem: String?
    @State private var showingCreateError = false
    @State private var phase = "正在请求原生引擎…"
    @State private var completedProject: DevelopmentProject?
    @State private var completedPrompt: String?
    private let kinds: [DevelopmentExtensionKind] = [.workspace, .app, .tweak, .commandLineTool, .preferenceBundle]
    private var selected: TemplateSummary? { extensions.flatMap(\.templates).first { $0.id == selectedID } }
    private var selectedKind: DevelopmentExtensionKind? { extensions.first { $0.templates.contains { $0.id == selectedID } }?.kind }
    private var isWorkspace: Bool { selectedID == "dev.openminis.devkit.workspace/empty" }
    private var projectName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? suggestion : name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var invalidName: Bool { ProjectName.validate(projectName) != nil || (!isWorkspace && projectName.count > 64) }
    var body: some View {
        Form {
            if working { Section { ProgressView(phase) } }
            if catalogLoading { Section { ProgressView("正在读取模板，可取消返回…") } }
            if let problem {
                Section("操作未完成") {
                    Text(problem).foregroundColor(.red).textSelection(.enabled)
                    NavigationLink("修复工具链：安装 / 导入 / 选择新项目默认") { DevelopmentEnvironmentView() }
                    Text("No toolchain is set up 表示原生创建未取得指定、默认或注册表首条工具链 ID；没有记录时请先安装或导入，无法只点一个默认值解决。SDK 自动选择兼容的最新已登记版本，无全局默认开关。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section {
                TextField(suggestion.isEmpty ? "项目名称" : suggestion, text: $name).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
            } header: { Text("名称") } footer: {
                Text("留空使用建议名称；原生引擎可按后续聊天意图自动命名。非工作区模板名称最多64字符。")
            }
            ForEach(kinds, id: \.rawValue) { kind in
                let offered = extensions.filter { $0.kind == kind }
                if !offered.isEmpty {
                    Section(kindTitle(kind)) {
                        ForEach(offered, id: \.id) { item in
                            if !item.problems.isEmpty {
                                VStack(alignment: .leading) { Text(DevelopmentChinese.text(item.displayName)); ForEach(item.problems, id: \.self) { Text($0).font(.caption).foregroundColor(.secondary) } }
                            }
                            ForEach(item.templates, id: \.id) { template in
                                Button { selectedID = template.id; seed(template) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(DevelopmentChinese.text(template.displayName)).foregroundColor(.primary)
                                            if let summary = template.summary { Text(DevelopmentChinese.text(summary)).font(.caption).foregroundColor(.secondary) }
                                            if let bytes = template.byteCount { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.caption2).foregroundColor(.secondary) }
                                        }
                                        Spacer()
                                        if selectedID == template.id { Image(systemName: "checkmark").accessibilityLabel("已选择") }
                                    }
                                }.disabled(!item.problems.isEmpty || working)
                            }
                        }
                    }
                }
            }
            if isWorkspace {
                Section {
                    TextField("https://github.com/owner/repository", text: $repository).keyboardType(.URL).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                } header: { Text("Git 仓库（可选）") } footer: {
                    Text("与 Apelin 一致：先创建工作区，再在新会话中让助手导入仓库并识别构建方式。令牌在 Git 设置中保存，不放入地址。")
                }
            }
            if let selected, !selected.parameters.isEmpty {
                Section("模板参数") {
                    ForEach(selected.parameters, id: \.name) { parameter in
                        VStack(alignment: .leading, spacing: 4) {
                            if parameter.kind == "boolean" || parameter.kind == "bool" {
                                Toggle(parameter.name, isOn: Binding(get: { values[parameter.name] == "true" }, set: { values[parameter.name] = $0 ? "true" : "false" }))
                            } else {
                                TextField(parameter.name, text: Binding(get: { values[parameter.name] ?? "" }, set: { values[parameter.name] = $0 })).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                            }
                            if let summary = parameter.summary { Text(DevelopmentChinese.text(summary)).font(.caption).foregroundColor(.secondary) }
                            if ["bundleIDList", "executableList", "architectureMap"].contains(parameter.kind) || parameter.kind.lowercased().contains("array") || parameter.kind.lowercased().contains("list") || parameter.kind.lowercased().contains("map") { Text("此项按原生类型填写 JSON 数组或对象。").font(.caption2).foregroundColor(.secondary) }
                        }
                    }
                }
            }
            if !isWorkspace {
                Section("本 Minis 隔离引擎的环境") {
                    Text("非工作区模板需要已登记的默认工具链与兼容 SDK；独立 Apelin 的登记不会自动共享。创建后的 Swift/C 组件可用性仍由原生检查决定。")
                        .font(.caption).foregroundColor(.secondary)
                    NavigationLink("查看实际工具链 / SDK 与修复环境") { DevelopmentEnvironmentView() }
                }
            }
            if problem != nil { Section { Button("重新读取模板") { Task { await load() } }.disabled(catalogLoading) } }
        }
        .disabled(working)
        .navigationTitle("新建项目")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(working) }
            ToolbarItem(placement: .confirmationAction) { Button("创建") { Task { await create() } }.disabled(working || catalogLoading || selected == nil || invalidName) }
        }
        .alert("无法创建项目", isPresented: $showingCreateError) {
            Button("确定", role: .cancel) { }
        } message: {
            Text(problem ?? "原生引擎未提供错误详情。")
        }
        .interactiveDismissDisabled(working)
        .task { await load() }
        .onDisappear {
            guard let project = completedProject else { return }
            let prompt = completedPrompt
            completedProject = nil; completedPrompt = nil
            // The sheet's content has left the view hierarchy before the
            // parent changes chat navigation. Deliver the result exactly once.
            onCreated?(project, prompt)
        }
    }
    private func kindTitle(_ kind: DevelopmentExtensionKind) -> String {
        switch kind { case .workspace: return "工作区"; case .app: return "应用"; case .tweak: return "插件"; case .commandLineTool: return "命令行工具"; case .preferenceBundle: return "偏好设置" }
    }
    private func seed(_ template: TemplateSummary) {
        values = Dictionary(uniqueKeysWithValues: template.parameters.map { parameter in
            let value = parameter.defaultValue
            let text: String
            if let string = value?.stringValue { text = string }
            else if let value, let data = try? JSONCoding.encode(value) { text = String(data: data, encoding: .utf8) ?? "" }
            else { text = "" }
            return (parameter.name, text)
        })
    }
    private func load() async {
        guard !catalogLoading, !working else { return }
        catalogLoading = true
        defer { catalogLoading = false }
        if suggestion.isEmpty {
            let occupied = Set(workspace.projects.map { $0.name.lowercased() })
            let fruits = ["Apple", "Apricot", "Avocado", "Banana", "Cherry", "Coconut", "Fig", "Grape", "Guava", "Kiwi", "Lemon", "Lime", "Lychee", "Mango", "Melon", "Nectarine", "Orange", "Papaya", "Peach", "Pear", "Pineapple", "Plum", "Raspberry", "Strawberry"]
            suggestion = fruits.first { !occupied.contains($0.lowercased()) } ?? "Project-\(UUID().uuidString.prefix(8))"
        }
        if extensions.isEmpty {
            let empty = TemplateSummary(id: "dev.openminis.devkit.workspace/empty", displayName: "Empty", summary: "空工作区，无需 SDK 或工具链。")
            extensions = [DevelopmentExtension(id: "dev.openminis.devkit.workspace", version: "1", kind: .workspace, displayName: "工作区", templates: [empty])]
            selectedID = empty.id
        }
        do {
            let catalog = try await DevelopmentAPI.send(ExtensionListRequest())
            var seen = Set<String>()
            extensions = catalog.extensions.map { item in
                var item = item
                item.templates = item.templates.filter { seen.insert($0.id).inserted }
                return item
            }
            if !extensions.flatMap(\.templates).contains(where: { $0.id == selectedID }),
               let first = extensions.filter({ $0.problems.isEmpty }).sorted(by: { ($0.kind == .workspace ? 0 : 1) < ($1.kind == .workspace ? 0 : 1) }).flatMap(\.templates).first {
                selectedID = first.id; seed(first)
            }
            if suggestion.isEmpty {
                let occupied = Set(workspace.projects.map { $0.name.lowercased() })
                let fruits = ["Apple", "Apricot", "Banana", "Cherry", "Grape", "Kiwi", "Lemon", "Lychee", "Mango", "Peach", "Pear", "Plum"]
                suggestion = fruits.first { !occupied.contains($0.lowercased()) } ?? "Project-\(UUID().uuidString.prefix(8))"
            }
            problem = nil
        } catch is CancellationError { return }
        catch { problem = error.localizedDescription }
    }
    private func create() async {
        guard let template = selected, !working, !catalogLoading, !invalidName else { return }
        let address = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        if isWorkspace && !address.isEmpty {
            guard let url = URLComponents(string: address), url.scheme?.lowercased() == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil else {
                problem = "请输入不含用户名或密码的 HTTPS 仓库地址。"; showingCreateError = true; return
            }
        }
        working = true; problem = nil; phase = "正在创建项目…"; defer { working = false }
        do {
            var fields: [String: JSONValue] = [:]
            for parameter in template.parameters {
                let text = values[parameter.name] ?? ""
                if text.isEmpty, parameter.defaultValue == nil { continue }
                if let initial = parameter.defaultValue {
                    let initialText = initial.stringValue ?? (try? JSONCoding.encode(initial)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    if text == initialText { continue }
                }
                do {
                    switch parameter.kind {
                    case "bool", "boolean", "integer", "number", "array", "string-array", "bundle-identifiers", "architectures", "object",
                         "bundleIDList", "executableList", "architectureMap":
                        fields[parameter.name] = try JSONCoding.decode(JSONValue.self, from: Data(text.utf8))
                    default:
                        if case .array? = parameter.defaultValue { fields[parameter.name] = try JSONCoding.decode(JSONValue.self, from: Data(text.utf8)) }
                        else if case .object? = parameter.defaultValue { fields[parameter.name] = try JSONCoding.decode(JSONValue.self, from: Data(text.utf8)) }
                        else { fields[parameter.name] = .string(text) }
                    }
                } catch {
                    throw MinisDevFailure(code: "bad_template_value", message: "参数 \(parameter.name)（\(parameter.kind)）需要有效 JSON：\(error.localizedDescription)")
                }
            }
            let created = try await DevelopmentAPI.send(ProjectCreateRequest(templateID: template.id, name: projectName, values: fields, automaticallyName: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            phase = "项目已创建，正在刷新项目列表…"
            await workspace.reload()
            workspace.selectedProjectID = created.projectID
            let project = workspace.projects.first { $0.id == created.projectID } ?? DevelopmentProject(id: created.projectID, name: created.name, path: created.path, displayName: created.name, kind: selectedKind?.rawValue ?? "workspace", automaticallyNamed: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, created: Date().timeIntervalSince1970)
            workspace.acceptCreated(project)
            let prompt = isWorkspace && !address.isEmpty ? "请使用 minis-dev 的 gitCloneInto 将 Git 仓库 \(address) 导入当前工作区，识别构建方式并告诉我结果。" : nil
            completedProject = project; completedPrompt = prompt
            dismiss()
        } catch {
            let detail = error.localizedDescription
            if let failure = error as? MinisDevFailure, failure.message == "No toolchain is set up. Set up a toolchain first." {
                problem = "Minis隔离引擎未取得可用工具链ID（指定值、注册默认或首条登记均未取得）。请先进入下方工具链页面安装或导入，等待原生任务完成；有记录后可在顶部直接选择新项目默认。独立Apelin登记不会自动共享。\n\n原生详情：\n" + detail
            } else if let failure = error as? MinisDevFailure, failure.message == "No SDK is available. Import an SDK first." {
                problem = "Minis隔离环境没有可用SDK。请导入与默认工具链兼容的SDK。\n\n原生详情：\n" + detail
            } else {
                problem = "原生项目创建未完成。请核对模板参数和本Minis引擎环境；不要因未知结果重复创建。\n\n原生详情：\n" + detail
            }
            showingCreateError = true
        }
    }
}
