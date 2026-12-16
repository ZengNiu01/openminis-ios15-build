// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentTemplatesView: View {
    @State private var extensions: [DevelopmentExtension] = []
    @State private var problem: String?
    var body: some View {
        List {
            ForEach(extensions, id: \.id) { item in
                Section(item.displayName + " · " + item.version) {
                    ForEach(item.templates, id: \.id) { template in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(DevelopmentChinese.text(template.displayName))
                            if let summary = template.summary { Text(DevelopmentChinese.text(summary)).font(.caption).foregroundColor(.secondary) }
                            if let count = template.byteCount { Text(ByteCountFormatter.string(fromByteCount: count, countStyle: .file)).font(.caption2) }
                            ForEach(template.parameters, id: \.name) { parameter in Text(parameter.name + " · " + parameter.kind).font(.caption2).foregroundColor(.secondary) }
                        }
                    }
                    ForEach(item.problems, id: \.self) { Text($0).font(.caption).foregroundColor(.red) }
                }
            }
            if let problem { Text(problem).foregroundColor(.red); Button("重试") { Task { await load() } } }
        }.navigationTitle("开发模板").task { await load() }.refreshable { await load() }
    }
    private func load() async {
        do { extensions = try await DevelopmentAPI.send(ExtensionListRequest()).extensions; problem = nil }
        catch { problem = error.localizedDescription }
    }
}

@MainActor struct DevelopmentInstallationsView: View {
    @State private var installations: [InstallationSummary] = []
    @State private var problem: String?
    @State private var task: DevelopmentSavedTask?
    var body: some View {
        List {
            ForEach(installations, id: \.installationID) { record in
                Section(record.packageID) {
                    MinisLabeledContent("版本", value: record.version)
                    Text(record.installedAt, style: .date)
                    if let reason = record.reason { Text(reason).font(.caption).foregroundColor(.secondary) }
                    if let build = record.buildID { NavigationLink("确认本次构建加载") { DevelopmentLoadCheckView(buildID: build, projectID: record.projectID) } }
                    Button("卸载此记录对应的安装包…", role: .destructive) { Task { await remove(record) } }.disabled(!record.removable)
                }
            }
            if installations.isEmpty { Text("暂无此原生引擎安装且仍存在的包。").foregroundColor(.secondary) }
            if let problem { Text(problem).foregroundColor(.red) }
            Button("刷新安装记录") { Task { await load() } }
        }.navigationTitle("已安装开发产物").task { await load() }.refreshable { await load() }
        .sheet(item: $task, onDismiss: { Task { await load() } }) { task in MinisNavigationStack { DevelopmentTaskView(task: task) } }
    }
    private func load() async {
        do { installations = try await DevelopmentAPI.send(InstallationListRequest()).installations; problem = nil }
        catch { problem = error.localizedDescription }
    }
    private func remove(_ record: InstallationSummary) async {
        do {
            let handle = try await DevelopmentAPI.send(RemovePackageRequest(installationID: record.installationID))
            task = DevelopmentTaskStore.shared.add(handle, title: "卸载 " + record.packageID, projectID: record.projectID); problem = nil
        } catch { problem = error.localizedDescription }
    }
}
