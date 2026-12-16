// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentEnvironmentToolchainView: View {
    @ObservedObject var model: DevelopmentEnvironmentModel
    let id: String
    @State private var task: DevelopmentEnvironmentTaskItem?
    @State private var remove = false
    private var record: ToolchainRecord? { model.toolchains.toolchains.first { $0.id == id } }
    var body: some View {
        Form {
            if let record {
                Section("工具链") {
                    DevelopmentEnvironmentValue("版本", record.version)
                    DevelopmentEnvironmentValue("实际默认", model.toolchains.defaultID == record.id ? "是（来自 toolchainStatus.defaultID）" : "否")
                    DevelopmentEnvironmentValue("ID", record.id)
                    DevelopmentEnvironmentValue("最高可读 SDK", record.newestSDK ?? "原生未设上限")
                    if let sdk = record.selfTestSDK { DevelopmentEnvironmentValue("自检使用 SDK", sdk) }
                    if record.predatesCurrentRetarget {
                        Text("此记录使用较早适配方案，可能缺少 otool / ar。重新安装不会切换已有项目绑定。")
                            .font(.footnote).foregroundColor(.orange)
                        if let replacement = ToolchainRecord.replacedReleases[record.version] { DevelopmentEnvironmentValue("原生替代版本", replacement) }
                    }
                }
                Section("组件与自检") {
                    ForEach(record.components, id: \.kind) { component in
                        VStack(alignment: .leading, spacing: 4) {
                            DevelopmentEnvironmentValue(component.kind.rawValue, component.selfCheckPassed.map { $0 ? "自检通过" : "自检未通过" } ?? "没有自检结论")
                            if let problem = component.problem { Text(problem).font(.footnote).foregroundColor(.orange) }
                        }
                    }
                    DevelopmentEnvironmentSelfTests(tests: record.selfTests ?? [])
                    Button("重新运行原生自检…") {
                        Task { task = await model.start(ToolchainSelfTestRequest(id: record.id), title: "CLT \(record.version) 自检") }
                    }.disabled(model.submitting)
                    if let requirements = record.swiftRequirements { DevelopmentEnvironmentSwiftRequirements(requirements: requirements) }
                    if let features = record.clangModuleCPUFeatures { DevelopmentEnvironmentValue("Clang modules CPU 信息", features.joined(separator: ", ")) }
                }
                Section("兼容的已安装 SDK") {
                    let compatible = DevelopmentEnvironmentPolicy.compatibleSDKs(for: record, in: model.sdks.sdks)
                    if compatible.isEmpty { Text("未返回符合原生 SDKVersionLimit 的已安装 SDK").foregroundColor(.secondary) }
                    ForEach(compatible, id: \.id) { sdk in
                        NavigationLink { DevelopmentEnvironmentSDKView(model: model, id: sdk.id) } label: { Text(sdk.canonicalName + " · " + sdk.version) }
                    }
                    Text("此列表只使用原生最高可读 SDK 规则，不承诺所有 Swift 接口均可编译。原生推荐/已验证的 Swift SDK 见下面的兼容性证据。")
                        .font(.caption).foregroundColor(.secondary)
                }
                if let compatibility = record.compatibility { DevelopmentEnvironmentCompatibility(compatibility: compatibility) }
                Section("记录元数据") {
                    if let path = record.path { DevelopmentEnvironmentValue("路径", path) }
                    if let value = record.origin { DevelopmentEnvironmentValue("来源", value) }
                    if let value = record.packageID { DevelopmentEnvironmentValue("包 ID", value) }
                    if let value = record.installationID { DevelopmentEnvironmentValue("安装 ID", value) }
                    if let value = record.contentDigest { DevelopmentEnvironmentValue("内容 SHA-256", value) }
                    if let value = record.fileCount { DevelopmentEnvironmentValue("文件数", String(value)) }
                    DevelopmentEnvironmentValue("适配方案", record.retargetScheme.map(String.init) ?? "旧记录（未声明）")
                }
                Section("管理") {
                    Button("设为新项目默认") {
                        Task { await model.acknowledge(ToolchainSetDefaultRequest(id: record.id)) }
                    }.disabled(model.submitting || model.toolchains.defaultID == record.id)
                    Text("仅改变新项目的后备选择；直接提交原生操作后刷新实际记录，无额外桥接确认。")
                        .font(.caption).foregroundColor(.secondary)
                    Button("导出 .apetc…") {
                        Task { task = await model.start(TransferExportRequest(kind: .toolchain, id: record.id), title: "导出工具链") }
                    }.disabled(model.submitting)
                    Button("移除工具链…", role: .destructive) { remove = true }.disabled(model.submitting)
                    if model.submitting { ProgressView("等待 runtime 处理…") }
                }
            } else {
                Section { Text("当前原生状态未返回此记录；可能已移除。刷新可以重新确认。") }
            }
            if let problem = model.statusProblem { Section { DevelopmentEnvironmentLoadError(problem: problem) { await model.refresh() } } }
            DevelopmentEnvironmentActionError(model: model)
        }
        .navigationTitle("工具链详情")
        .refreshable { await model.refresh() }
        .modifier(DevelopmentEnvironmentTaskSheet(model: model, selection: $task))
        .alert("移除此工具链？", isPresented: $remove) {
            Button("保留", role: .cancel) {}
            Button("交由 runtime 确认移除", role: .destructive) {
                Task { task = await model.start(ToolchainRemoveRequest(id: id), title: "移除工具链") }
            }
        } message: { Text("依赖此工具链的项目可能无法构建。此对话框不替代 runtime 的删除授权。") }
    }
}

struct DevelopmentEnvironmentSelfTests: View {
    let tests: [ToolchainSelfTestResult]
    var body: some View {
        if tests.isEmpty { Text("未返回自检用例，不视为通过").font(.caption).foregroundColor(.secondary) }
        ForEach(Array(tests.enumerated()), id: \.offset) { _, test in
            DisclosureGroup {
                DevelopmentEnvironmentValue("原生输出", test.detail.isEmpty ? "（无详细输出）" : test.detail)
                DevelopmentEnvironmentValue("用时（秒）", test.seconds.formatted())
            } label: {
                Label(test.language + " · " + test.architecture + (test.passed ? " · 通过" : " · 未通过"), systemImage: test.passed ? "checkmark.circle" : "xmark.circle")
                    .foregroundColor(test.passed ? .green : .red)
            }
        }
    }
}

struct DevelopmentEnvironmentCompatibility: View {
    let compatibility: ToolchainCompatibility
    var body: some View {
        Section("原生兼容性与验证证据") {
            Group {
                DevelopmentEnvironmentValue("元数据修订", String(compatibility.revision))
                DevelopmentEnvironmentValue("宿主架构", compatibility.hostArchitecture)
                DevelopmentEnvironmentValue("最低宿主", compatibility.minimumHost)
                DevelopmentEnvironmentValue("宿主 CPU 要求", compatibility.cpuFeatures.joined(separator: ", "))
            }
            DevelopmentEnvironmentValue("推荐 SDK", compatibility.recommendedSDK)
            DevelopmentEnvironmentValue("已验证 SDK", compatibility.verifiedSDKs.joined(separator: ", "))
            if let value = compatibility.recommendedSwiftSDK { DevelopmentEnvironmentValue("Swift 推荐 SDK", value) }
            DevelopmentEnvironmentValue("Swift 已验证 SDK", compatibility.verifiedSwiftSDKs.joined(separator: ", "))
            if let value = compatibility.swiftMinimumHostBasis { DevelopmentEnvironmentValue("Swift 宿主策略依据", value) }
            DevelopmentEnvironmentValue("Swift 已验证宿主", compatibility.swiftVerifiedHosts.joined(separator: ", "))
            ForEach(Array(compatibility.notes.enumerated()), id: \.offset) { _, note in Text(note).font(.footnote) }
            DisclosureGroup("完整原生元数据") {
                ForEach(DevelopmentEnvironmentField.flatten(try? JSONValue(encoding: compatibility))) { field in
                    DevelopmentEnvironmentValue(field.id, field.value)
                }
            }
            Text("静态指令清单含可选/受保护路径，仅作证据展示，不在 UI 自行推导支持性或限制 SDK 导入。")
                .font(.caption).foregroundColor(.secondary)
        }
    }
}

@MainActor struct DevelopmentEnvironmentSDKView: View {
    @ObservedObject var model: DevelopmentEnvironmentModel
    let id: String
    @State private var remove = false
    @State private var task: DevelopmentEnvironmentTaskItem?
    private var record: SDKRecord? { model.sdks.sdks.first { $0.id == id } }
    var body: some View {
        Form {
            if let record {
                Section("SDK") {
                    DevelopmentEnvironmentValue("名称", record.canonicalName)
                    DevelopmentEnvironmentValue("版本", record.version)
                    DevelopmentEnvironmentValue("ID", record.id)
                    DevelopmentEnvironmentValue("架构 / targets", record.targets.joined(separator: ", "))
                    if let swift = record.swiftCompilerVersion { DevelopmentEnvironmentValue("Swift interfaces 编译器", swift) }
                    if let digest = record.digest { DevelopmentEnvironmentValue("树 SHA-256", digest) }
                    if let origin = record.origin { DevelopmentEnvironmentValue("原始来源", origin) }
                    DevelopmentEnvironmentValue("路径", record.path)
                }
                Section("兼容的工具链") {
                    ForEach(model.sortedToolchains, id: \.id) { toolchain in
                        DevelopmentEnvironmentValue("CLT " + toolchain.version,
                            SDKVersionLimit.allows(sdkVersion: record.version, newestSDK: toolchain.newestSDK) ? "符合原生最高可读 SDK 规则" : "超过工具链可读 SDK 上限")
                    }
                    Text("兼容性说明不阻止导入；项目检查仍是实际构建的依据。此协议无 SDK 全局默认/独立自检功能。")
                        .font(.caption).foregroundColor(.secondary)
                }
                if !record.warnings.isEmpty {
                    Section("原生检查警告") {
                        ForEach(Array(record.warnings.enumerated()), id: \.offset) { _, warning in Text(warning).font(.footnote) }
                    }
                }
                Section("管理") {
                    Button("导出 .apesdk…") {
                        Task { task = await model.start(TransferExportRequest(kind: .sdk, id: id), title: "导出 SDK") }
                    }.disabled(model.submitting)
                    Button("移除此 SDK…", role: .destructive) { remove = true }.disabled(model.submitting)
                    if model.submitting { ProgressView("等待 runtime 处理…") }
                }
            } else { Section { Text("当前原生状态未返回此 SDK；可能已移除。") } }
            if let problem = model.sdkProblem { Section { DevelopmentEnvironmentLoadError(problem: problem) { await model.refresh() } } }
            DevelopmentEnvironmentActionError(model: model)
        }
        .navigationTitle("SDK 详情")
        .refreshable { await model.refresh() }
        .modifier(DevelopmentEnvironmentTaskSheet(model: model, selection: $task))
        .alert("移除此 SDK？", isPresented: $remove) {
            Button("保留", role: .cancel) {}
            Button("交由 runtime 确认移除", role: .destructive) { Task { await model.acknowledge(SDKRemoveRequest(id: id)) } }
        } message: { Text("将删除 SDK 文件；项目正在使用的 SDK 由原生服务拒绝删除。权限确认仍由 runtime 保留。") }
    }
}
