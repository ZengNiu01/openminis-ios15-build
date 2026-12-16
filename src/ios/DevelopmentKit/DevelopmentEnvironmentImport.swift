// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentEnvironmentImportView: View {
    @ObservedObject var model: DevelopmentEnvironmentModel
    let kind: TransferKind
    private enum Mode: String, CaseIterable { case file = "文件", url = "HTTPS URL", repository = "仓库分支", inbox = "inbox" }
    @State private var mode: Mode = .file
    @State private var link = ""
    @State private var repository = ""
    @State private var branch = ""
    @State private var inbox = ""
    @State private var picker = false
    @State private var file: DevelopmentEnvironmentOpenedFile?
    @State private var inspection: TransferInspection?
    @State private var inspectedInbox = ""
    @State private var localProblem: String?
    @State private var task: DevelopmentEnvironmentTaskItem?
    private var modes: [Mode] { kind == .sdk ? Mode.allCases : [.file, .inbox] }
    private var cleanInbox: String { inbox.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var transferExpected: Bool {
        switch mode {
        case .file: return file?.transferKind != nil
        case .inbox: return TransferKind(fileName: cleanInbox) != nil
        case .url, .repository: return false
        }
    }
    private var validInspection: Bool { inspection?.importable == true && (mode == .file ? file != nil : inspectedInbox == cleanInbox) }

    var body: some View {
        Form {
            Section("导入方式") {
                Picker("来源", selection: $mode) { ForEach(modes, id: \.self) { Text($0.rawValue).tag($0) } }.disabled(model.submitting)
                Text(kind == .sdk
                     ? "SDK 归档支持 zip / tar.xz / tar.zst；文件夹由 iOS 协调为临时 ZIP，经 FD 导入。原生 .apesdk 必须先检查再确认导入。"
                     : "导入 .apetc 时先读取原生 manifest 检查结果。也可导入 CLTools_Executables.pkg（C 组件）；Swift/辅助组件请在 Apple 目录按原生能力选择。")
                    .font(.footnote).foregroundColor(.secondary)
            }
            sourceFields.disabled(model.submitting)
            if let inspection { inspectionSection(inspection) }
            if let localProblem { Section("文件/输入错误") { Text(localProblem).foregroundColor(.red).textSelection(.enabled) } }
            Section("提交到当前 runtime") {
                if transferExpected {
                    Button("重新检查转移文件") { Task { await inspect() } }.disabled(model.submitting)
                    Button("导入已检查的文件，交由 runtime 确认…") { Task { await importSelected() } }
                        .disabled(!validInspection || model.submitting)
                } else {
                    Button("导入，交由 runtime 确认…") { Task { await importSelected() } }
                        .disabled(model.submitting || !canSubmit)
                }
                if model.submitting { ProgressView("等待检查/确认/受理…") }
                Text("选中文件不等于安装成功。导入后持续读取 environmentAttach，直到真实 success / fail / cancel / interrupted 终态。超时先刷新任务，不自动重复导入。")
                    .font(.caption).foregroundColor(.secondary)
            }
            DevelopmentEnvironmentActionError(model: model)
        }
        .navigationTitle(kind == .sdk ? "导入 SDK" : "导入工具链")
        .fileImporter(isPresented: $picker, allowedContentTypes: kind == .sdk ? [.item, .folder] : [.item], allowsMultipleSelection: false) { result in
            switch result {
            case let .success(urls): if let url = urls.first { Task { await picked(url) } }
            case let .failure(error): localProblem = DevelopmentEnvironmentModel.message(error)
            }
        }
        .onChange(of: mode) { _ in inspection = nil; localProblem = nil }
        .onChange(of: inbox) { _ in inspection = nil }
        .modifier(DevelopmentEnvironmentTaskSheet(model: model, selection: $task))
    }
    @ViewBuilder private var sourceFields: some View {
        switch mode {
        case .file:
            Section("文件与文件夹") {
                Button("从文件 App 选择…") { picker = true }.disabled(model.submitting)
                if let file { DevelopmentEnvironmentValue("已选择（由当前 runtime 传递只读 FD）", file.fileName) }
                Text("SDK 归档直接通过当前 runtime 的只读 FD 导入；文件夹由 iOS 协调生成临时 ZIP，再走同一权限确认与原生检查。")
                    .font(.caption).foregroundColor(.secondary)
            }
        case .url:
            Section("HTTPS 归档") {
                TextField("https://…/iPhoneOS.sdk.tar.zst", text: $link).textInputAutocapitalization(.never).minisAutocorrectionDisabled().keyboardType(.URL)
                Text("将原始 HTTPS URL 交给 SDKSource.url；不在 UI 下载或执行内容。").font(.caption).foregroundColor(.secondary)
            }
        case .repository:
            Section("原始仓库与分支") {
                TextField("HTTPS repository URL", text: $repository).textInputAutocapitalization(.never).minisAutocorrectionDisabled().keyboardType(.URL)
                TextField("完整原始 branch，例如 sdk/iPhoneOS…", text: $branch).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
            }
        case .inbox:
            Section("隔离服务 inbox") {
                TextField("inbox 内相对路径（归档或 SDK 文件夹）", text: $inbox).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                Text("使用当前原生数据目录的 inbox；不复制任意宿主路径，不使用原 Apelin App 的路径。文件夹可用此流程导入；转移文件仍先检查。")
                    .font(.caption).foregroundColor(.secondary)
                if TransferKind(fileName: cleanInbox) != nil {
                    Button("读取原生转移文件检查") { Task { await inspect() } }.disabled(model.submitting || cleanInbox.isEmpty)
                }
            }
        }
    }
    private var canSubmit: Bool {
        switch mode {
        case .file: return file != nil
        case .url: return DevelopmentEnvironmentPolicy.validateHTTPS(link) != nil
        case .repository: return DevelopmentEnvironmentPolicy.validateHTTPS(repository) != nil && !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .inbox: return !cleanInbox.isEmpty && !cleanInbox.contains("\0") && (kind == .sdk || TransferKind(fileName: cleanInbox) == kind)
        }
    }
    private func inspectionSection(_ value: TransferInspection) -> some View {
        Section("原生转移文件检查") {
            DevelopmentEnvironmentValue("名称", value.summary.name)
            DevelopmentEnvironmentValue("类型", value.summary.kind.rawValue)
            DevelopmentEnvironmentValue("创建程序", value.summary.createdBy)
            DevelopmentEnvironmentValue("文件数", String(value.summary.fileCount))
            DevelopmentEnvironmentValue("归档大小", ByteCountFormatter.string(fromByteCount: value.fileSize, countStyle: .file))
            DevelopmentEnvironmentValue("原生判断", value.importable ? "允许发起导入（尚未导入）" : "不可导入")
            if let id = value.existingID { DevelopmentEnvironmentValue("已存在记录", id) }
            ForEach(Array(value.problems.enumerated()), id: \.offset) { _, problem in Text(problem).foregroundColor(.red) }
            ForEach(Array(value.notes.enumerated()), id: \.offset) { _, note in Text(note).font(.footnote) }
            Text("检查只读取 manifest，不等于负载摘要校验通过。导入任务仍由原生流程验证全部成员、在本机适配安装/注册。")
                .font(.caption).foregroundColor(.secondary)
        }
    }
    private func picked(_ url: URL) async {
        file = nil; inspection = nil; localProblem = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
                guard kind == .sdk else { throw DevelopmentEnvironmentError.invalidFile }
                task = await model.action { self.model.register(try await DevelopmentEnvironmentFileBridge.importFolder(url), title: "SDK 文件夹导入") }
                return
            }
            let opened = try DevelopmentEnvironmentOpenedFile(url: url)
            if let expected = opened.transferKind {
                guard expected == kind else { throw DevelopmentEnvironmentError.invalidFile }
            } else if kind == .toolchain && url.pathExtension.lowercased() != "pkg" {
                throw DevelopmentEnvironmentError.invalidFile
            }
            file = opened
            if opened.transferKind != nil { await inspect() }
        } catch { localProblem = DevelopmentEnvironmentModel.message(error) }
    }
    private func inspect() async {
        localProblem = nil; inspection = nil
        do {
            let selectedInbox = cleanInbox
            if mode == .file {
                guard let file, file.transferKind == kind else { throw DevelopmentEnvironmentError.invalidFile }
                inspection = await model.action {
                    try await DevelopmentEnvironmentFileBridge.send(TransferInspectRequest(source: .file(DescriptorSlot(index: 0)), fileName: file.fileName), file: file)
                }
            } else {
                guard mode == .inbox, TransferKind(fileName: selectedInbox) == kind else { throw DevelopmentEnvironmentError.invalidFile }
                inspection = await model.action {
                    try await DevelopmentAPI.send(TransferInspectRequest(source: .inbox(path: selectedInbox), fileName: (selectedInbox as NSString).lastPathComponent))
                }
                inspectedInbox = selectedInbox
            }
            if let value = inspection, value.summary.kind != kind {
                inspection = nil
                throw DevelopmentEnvironmentError.invalidFile
            }
        } catch { localProblem = DevelopmentEnvironmentModel.message(error) }
    }
    private func importSelected() async {
        localProblem = nil
        do {
            if transferExpected {
                guard validInspection, inspection?.summary.kind == kind else { throw DevelopmentEnvironmentError.invalidFile }
                if mode == .file {
                    guard let file else { throw DevelopmentEnvironmentError.invalidFile }
                    task = await model.action {
                        let handle = try await DevelopmentEnvironmentFileBridge.send(TransferImportRequest(source: .file(DescriptorSlot(index: 0)), fileName: file.fileName, kind: kind), file: file)
                        return self.model.register(handle, title: "导入 " + file.fileName)
                    }
                } else {
                    task = await model.start(TransferImportRequest(source: .inbox(path: cleanInbox), fileName: (cleanInbox as NSString).lastPathComponent, kind: kind), title: "转移文件导入")
                }
                return
            }
            switch mode {
            case .file:
                guard let file else { throw DevelopmentEnvironmentError.invalidFile }
                task = await model.action {
                    let handle: TaskHandle
                    if kind == .sdk {
                        handle = try await DevelopmentEnvironmentFileBridge.send(SDKImportRequest(source: .file(DescriptorSlot(index: 0))), file: file)
                    } else {
                        handle = try await DevelopmentEnvironmentFileBridge.send(ToolchainSetupRequest(source: .package(DescriptorSlot(index: 0)), components: [.c]), file: file)
                    }
                    return self.model.register(handle, title: "导入 " + file.fileName)
                }
            case .url:
                guard kind == .sdk, let url = DevelopmentEnvironmentPolicy.validateHTTPS(link) else { throw DevelopmentEnvironmentError.invalidURL }
                task = await model.start(SDKImportRequest(source: .url(url)), title: "SDK URL 导入")
            case .repository:
                guard kind == .sdk, let url = DevelopmentEnvironmentPolicy.validateHTTPS(repository) else { throw DevelopmentEnvironmentError.invalidURL }
                let originalBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !originalBranch.isEmpty else { throw DevelopmentEnvironmentError.invalidURL }
                task = await model.start(SDKImportRequest(source: .repository(url: url, branch: originalBranch)), title: "SDK 仓库导入")
            case .inbox:
                guard kind == .sdk, !cleanInbox.isEmpty else { throw DevelopmentEnvironmentError.invalidFile }
                task = await model.start(SDKImportRequest(source: .inbox(path: cleanInbox)), title: "SDK inbox 导入")
            }
        } catch { localProblem = DevelopmentEnvironmentModel.message(error) }
    }
}
