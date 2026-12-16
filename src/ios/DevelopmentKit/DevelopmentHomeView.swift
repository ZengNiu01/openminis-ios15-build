// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@MainActor struct DevelopmentCenterView: View {
    @ObservedObject private var model = DevelopmentCenterModel.shared
    @ObservedObject private var tasks = DevelopmentTaskStore.shared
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
            Section("任务历史") {
                ForEach(tasks.tasks) { task in NavigationLink(task.title) { DevelopmentTaskView(task: task) } }
            }
            Section("高级诊断") { NavigationLink("原始协议控制台") { DevelopmentManualConsoleView() } }
        }
        .navigationTitle("开发中心")
    }
}
