// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@MainActor struct DevelopmentCenterView: View {
    @ObservedObject private var model = DevelopmentCenterModel.shared
    @ObservedObject private var tasks = DevelopmentTaskStore.shared
    @State private var expanded = false
    @State private var showClearConfirm = false
    /// Collapsed by default past this many records, so a long history never
    /// pushes the rest of the centre off the screen.
    private static let collapsedCount = 5
    private var visibleTasks: [DevelopmentSavedTask] {
        expanded ? tasks.tasks : Array(tasks.tasks.prefix(Self.collapsedCount))
    }
    var body: some View {
        List {
            Section("原生引擎") {
                Text(model.serviceState).font(.footnote)
                Toggle("允许助手调用原生开发工具", isOn: $model.cliEnabled)
                Text("项目构建在 iOS 原生引擎中执行。安装、发布和环境修改仍逐次确认。").font(.caption).foregroundColor(.secondary)
                Button("检查服务连接") { model.run(operation: "hello", json: "{}") }.disabled(model.busy)
            }
            Section("环境与发布") {
                NavigationLink("开发模板目录") { DevelopmentTemplatesView() }
                NavigationLink("已安装开发产物") { DevelopmentInstallationsView() }
                NavigationLink("原生终端") { DevelopmentNativeTerminalView() }
                NavigationLink("原生日志与崩溃") { DevelopmentDiagnosticsView() }
                NavigationLink("屏幕与界面调试") { DevelopmentScreenView() }
                NavigationLink("导入项目归档") { DevelopmentProjectTransferView() }
            }
            Section {
                ForEach(visibleTasks) { task in NavigationLink(task.title) { DevelopmentTaskView(task: task) } }
                if tasks.tasks.count > Self.collapsedCount {
                    Button(expanded ? "收起" : "展开全部 \(tasks.tasks.count) 条") { expanded.toggle() }
                }
                if !tasks.tasks.isEmpty {
                    Button(role: .destructive) { showClearConfirm = true } label: {
                        Label("清空任务历史", systemImage: "trash")
                    }
                }
            } header: {
                HStack {
                    Text("任务历史")
                    Spacer(minLength: 8)
                    if !tasks.tasks.isEmpty {
                        Text("\(tasks.tasks.count) / \(DevelopmentTaskStore.limit)")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            Section("高级诊断") { NavigationLink("原始协议控制台") { DevelopmentManualConsoleView() } }
        }
        .navigationTitle("开发中心")
        .confirmationDialog("清空任务历史？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) { tasks.clear() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("只删除这里的任务记录，不会取消或影响已经完成、正在运行的原生任务。")
        }
    }
}
