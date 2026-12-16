// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentProjectTransferView: View {
    var project: DevelopmentProject? = nil
    @State private var choosing = false
    @State private var file: DevelopmentEnvironmentOpenedFile?
    @State private var inspection: TransferInspection?
    @State private var projectName = ""
    @State private var task: DevelopmentSavedTask?
    @State private var problem: String?
    @State private var busy = false
    var body: some View {
        Form {
            if let project {
                Section("导出项目") {
                    Text(project.title)
                    Text("归档包含项目源文件和仓库资料。分享前检查源文件中是否包含私人配置。").font(.caption).foregroundColor(.secondary)
                    Button("创建 .apeproj 归档…") { Task { await export(project) } }.disabled(busy)
                }
            }
            Section("导入项目") {
                Button("从文件选择 .apeproj") { choosing = true }.disabled(busy)
                if let file { Text(file.fileName).font(.footnote) }
                if let inspection {
                    MinisLabeledContent("名称", value: inspection.summary.name)
                    MinisLabeledContent("类型", value: inspection.summary.kind.rawValue)
                    MinisLabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: inspection.fileSize, countStyle: .file))
                    ForEach(inspection.notes, id: \.self) { Text($0).font(.caption) }
                    ForEach(inspection.problems, id: \.self) { Text($0).foregroundColor(.red) }
                    TextField("新项目目录名称", text: $projectName).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                    Button("确认导入归档…") { Task { await importFile() } }.disabled(!inspection.importable || inspection.summary.kind != .project || busy)
                }
            }
            if busy { ProgressView("原生引擎处理中…") }
            if let problem { Text(problem).foregroundColor(.red).textSelection(.enabled) }
        }
        .navigationTitle("项目迁移")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            Task {
                do {
                    guard let url = try result.get().first else { return }
                    let opened = try DevelopmentEnvironmentOpenedFile(url: url)
                    guard opened.transferKind == .project else { throw MinisDevFailure(code: "wrong_transfer", message: "请选择 .apeproj 项目归档。") }
                    file = opened; inspection = nil
                    inspection = try await DevelopmentEnvironmentFileBridge.send(TransferInspectRequest(source: .file(DescriptorSlot(index: 0)), fileName: opened.fileName), file: opened)
                    projectName = inspection?.suggestedName ?? inspection?.summary.name ?? ""
                    problem = nil
                } catch { problem = error.localizedDescription }
            }
        }
        .sheet(item: $task, onDismiss: { Task { await DevelopmentWorkspaceStore.shared.reload() } }) { task in
            MinisNavigationStack {
                if task.handle.kind == .environment {
                    DevelopmentEnvironmentTaskView(model: DevelopmentEnvironmentTaskModel(handle: task.handle), title: task.title, onFinish: { await DevelopmentWorkspaceStore.shared.reload() })
                } else { DevelopmentTaskView(task: task) }
            }
        }
    }
    private func export(_ project: DevelopmentProject) async {
        busy = true; defer { busy = false }
        do {
            let handle = try await DevelopmentAPI.send(TransferExportRequest(kind: .project, id: project.id))
            task = DevelopmentTaskStore.shared.add(handle, title: "导出 \(project.title)", projectID: project.id); problem = nil
        } catch { problem = error.localizedDescription }
    }
    private func importFile() async {
        guard let file, let inspection, inspection.importable, inspection.summary.kind == .project else { return }
        busy = true; defer { busy = false }
        do {
            let handle = try await DevelopmentEnvironmentFileBridge.send(TransferImportRequest(source: .file(DescriptorSlot(index: 0)), fileName: file.fileName, kind: .project, projectName: projectName.isEmpty ? nil : projectName), file: file)
            task = DevelopmentTaskStore.shared.add(handle, title: "导入项目"); problem = nil
        } catch { problem = error.localizedDescription }
    }
}
