// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinProtocol

@MainActor struct DevelopmentEnvironmentSDKCatalogView: View {
    @ObservedObject var model: DevelopmentEnvironmentModel
    @State private var task: DevelopmentEnvironmentTaskItem?
    var body: some View {
        List {
            Section {
                Text("按原生 sdkList(includeSources: true, readSources: true) 读取所有配置源及其原始分支；此操作会联网。不会把源失败当作空目录。")
                    .font(.footnote).foregroundColor(.secondary)
                Button("重新读取所有源与 offer") { Task { await model.readSources() } }.disabled(model.readingSources)
                if model.readingSources { ProgressView("读取源分支…") }
                if let problem = model.sourceProblem { DevelopmentEnvironmentLoadError(problem: problem) { await model.readSources() } }
                NavigationLink("从 URL、文件、仓库或 inbox 导入…") { DevelopmentEnvironmentImportView(model: model, kind: .sdk) }
            }
            if model.sourceRows.isEmpty && !model.readingSources { Section { Text("原生服务未返回配置源；仍可使用其他导入方式。") } }
            ForEach(model.sourceRows) { row in
                Section(row.source.name) {
                    DevelopmentEnvironmentValue("仓库 URL", row.source.url)
                    DevelopmentEnvironmentValue("启用状态", row.source.enabled ? "已启用" : "已停用（不发起导入）")
                    DevelopmentEnvironmentValue("分支前缀", row.source.branchPrefix)
                    if let note = row.source.note { Text(note).font(.footnote).foregroundColor(.secondary) }
                    if let problem = row.source.problem { Text(problem).font(.footnote).foregroundColor(.red) }
                    if row.source.branches == nil { Text("尚未返回分支。可重新读取源。").font(.caption).foregroundColor(.secondary) }
                    if row.source.branches?.isEmpty == true { Text("原生源未提供 offer").font(.caption).foregroundColor(.secondary) }
                    ForEach(Array(branches(row.source).enumerated()), id: \.offset) { _, branch in
                        offer(source: row.source, branch: branch)
                    }
                }
            }
            Section {
                Text("源名称、URL、前缀、启用状态和错误均按服务原样显示。当前协议只列出源，未定义修改源的操作；不会伪造“保存下载源”设置。")
                    .font(.caption).foregroundColor(.secondary)
            }
            DevelopmentEnvironmentActionError(model: model)
        }
        .navigationTitle("SDK 下载源")
        .task { await model.readSources() }
        .refreshable { await model.readSources() }
        .modifier(DevelopmentEnvironmentTaskSheet(model: model, selection: $task))
    }
    private func branches(_ source: SDKSourceStatus) -> [String] {
        (source.branches ?? []).sorted {
            DevelopmentEnvironmentPolicy.versionName(branch: $0, prefix: source.branchPrefix)
                .compare(DevelopmentEnvironmentPolicy.versionName(branch: $1, prefix: source.branchPrefix), options: .numeric) == .orderedDescending
        }
    }
    private func offer(source: SDKSourceStatus, branch: String) -> some View {
        let canonicalName = DevelopmentEnvironmentPolicy.canonicalName(branch: branch, prefix: source.branchPrefix)
        let installed = model.sdks.sdks.contains { $0.canonicalName.lowercased() == canonicalName.lowercased() }
        return Button {
            Task { task = await model.start(SDKImportRequest(source: .repository(url: source.url, branch: branch)), title: "导入 " + canonicalName) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(DevelopmentEnvironmentPolicy.versionName(branch: branch, prefix: source.branchPrefix))
                    Text(branch).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if installed { Label("已安装", systemImage: "checkmark").font(.caption) }
                else { Image(systemName: "arrow.down.circle") }
            }
        }
        .disabled(!source.enabled || installed || model.submitting)
        .accessibilityLabel(canonicalName + (installed ? "，已安装" : "，从此原始分支导入"))
    }
}
