// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

/// Route entry; navigation is supplied by the host settings UI. iOS 16+ only APIs.
@MainActor struct DevelopmentEnvironmentView: View {
    @StateObject private var model = DevelopmentEnvironmentModel()
    @State private var automaticTask: DevelopmentEnvironmentTaskItem?
    var body: some View {
        Form {
            Section {
                Label("工具链与 SDK", systemImage: "hammer.fill").font(.headline)
                Text("目录、设备支持性和任务结果由原生服务提供。安装、导入和自检会在设备原生环境执行，请按返回结果确认完成状态。")
                    .font(.footnote).foregroundColor(.secondary)
                Button { Task { await model.refresh() } } label: { Label("刷新已安装环境", systemImage: "arrow.clockwise") }
                    .disabled(model.refreshing)
                Button {
                    Task { automaticTask = await model.prepareAutomatically(swift: false) }
                } label: { Label("自动准备工具链与 SDK", systemImage: "arrow.down.circle") }
                    .disabled(model.submitting || model.refreshing)
                Button("自动准备含 Swift 的环境") {
                    Task { automaticTask = await model.prepareAutomatically(swift: true) }
                }.disabled(model.submitting || model.refreshing)
                Text("自动复用兼容环境，缺项交给 Apelin 原生下载／安装／自检；任务完成后再点一次复核。SDK源连接失败会保留具体诊断，不伪造成功。")
                    .font(.caption).foregroundColor(.secondary)
                if model.refreshing { ProgressView("读取原生记录…") }
                if let date = model.lastRead { Text("最近读取：" + date.formatted()).font(.caption).foregroundColor(.secondary) }
            }
            Section("已安装工具链") {
                if let problem = model.statusProblem { DevelopmentEnvironmentLoadError(problem: problem) { await model.refresh() } }
                if model.toolchains.toolchains.isEmpty { Text("尚无已安装记录").foregroundColor(.secondary) }
                ForEach(model.sortedToolchains, id: \.id) { record in
                    NavigationLink { DevelopmentEnvironmentToolchainView(model: model, id: record.id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Command Line Tools \(record.version)")
                                if model.toolchains.defaultID == record.id { Label("默认", systemImage: "checkmark.circle.fill").font(.caption).foregroundColor(.accentColor) }
                            }
                            Text(record.components.map { $0.kind.rawValue }.joined(separator: " · ")).font(.caption).foregroundColor(.secondary)
                            if record.predatesCurrentRetarget { Text("较早适配方案；可重新安装以补充 otool / ar").font(.caption).foregroundColor(.orange) }
                        }
                    }
                }
                if let id = model.toolchains.defaultID, !model.toolchains.toolchains.contains(where: { $0.id == id }) {
                    DevelopmentEnvironmentValue("原生默认 ID（记录未返回）", id)
                }
                NavigationLink("从 Apple 完整目录安装…") { DevelopmentEnvironmentCatalogView(model: model) }
                NavigationLink("从工具链文件导入…") { DevelopmentEnvironmentImportView(model: model, kind: .toolchain) }
            }
            Section("已安装 SDK") {
                if let problem = model.sdkProblem { DevelopmentEnvironmentLoadError(problem: problem) { await model.refresh() } }
                if model.sdks.sdks.isEmpty { Text("尚无已安装记录").foregroundColor(.secondary) }
                ForEach(model.sortedSDKs, id: \.id) { record in
                    NavigationLink { DevelopmentEnvironmentSDKView(model: model, id: record.id) } label: {
                        VStack(alignment: .leading) {
                            Text(record.canonicalName)
                            Text(record.version + " · " + record.targets.joined(separator: ", ")).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                NavigationLink("SDK 下载源与完整 offer…") { DevelopmentEnvironmentSDKCatalogView(model: model) }
                NavigationLink("从 URL、文件或 inbox 导入 SDK…") { DevelopmentEnvironmentImportView(model: model, kind: .sdk) }
                Text("SDK 协议没有全局默认或独立自检操作。兼容性按具体工具链显示；SDK 最终绑定与检查由项目环境完成，不伪造默认标记。")
                    .font(.caption).foregroundColor(.secondary)
            }
            DevelopmentEnvironmentActionError(model: model)
        }
        .modifier(DevelopmentEnvironmentTaskSheet(model: model, selection: $automaticTask))
        .navigationTitle("工具链与 SDK")
        .task { await model.refresh() }
        .refreshable { await model.refresh() }
    }
}

struct DevelopmentEnvironmentValue: View {
    let title: String
    let value: String
    init(_ title: String, _ value: String) { self.title = title; self.value = value }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.subheadline).textSelection(.enabled)
        }.padding(.vertical, 2)
    }
}

struct DevelopmentEnvironmentLoadError: View {
    let problem: String
    var retry: () async -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("读取失败；保留上次成功数据", systemImage: "exclamationmark.triangle").font(.subheadline)
            Text(problem).font(.footnote).foregroundColor(.red).textSelection(.enabled)
            Button("重试读取") { Task { await retry() } }
        }
    }
}

@MainActor struct DevelopmentEnvironmentActionError: View {
    @ObservedObject var model: DevelopmentEnvironmentModel
    var body: some View {
        if let problem = model.actionProblem {
            Section("操作未确认完成") {
                Text(problem).foregroundColor(.red).textSelection(.enabled)
                Text("请求超时可能已经提交。先刷新状态/恢复任务，再手动重试；本界面不会自动重发安装或删除。")
                    .font(.caption).foregroundColor(.secondary)
                Button("刷新状态后重试") { Task { await model.refresh() } }
                Button("收起错误") { model.actionProblem = nil }
            }
        }
    }
}

@MainActor struct DevelopmentEnvironmentTaskSheet: ViewModifier {
    @ObservedObject var model: DevelopmentEnvironmentModel
    @Binding var selection: DevelopmentEnvironmentTaskItem?
    func body(content: Content) -> some View {
        content.sheet(item: $selection) { item in
            MinisNavigationStack {
                DevelopmentEnvironmentTaskView(model: model.observer(for: item), title: item.title) { await model.refresh() }
                    .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("关闭") { selection = nil } } }
            }
        }
    }
}
