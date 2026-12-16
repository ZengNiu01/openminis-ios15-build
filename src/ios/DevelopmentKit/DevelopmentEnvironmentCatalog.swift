// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentEnvironmentCatalogView: View {
    @ObservedObject var model: DevelopmentEnvironmentModel
    var body: some View {
        List {
            Section {
                Text("来自 Apple 软件更新目录，不需要 Apple ID。包含 C / C++ / Objective-C；可选 Swift 与辅助组件。所需兼容 SDK 由原生安装流程获取。")
                    .font(.footnote).foregroundColor(.secondary)
                Button("刷新完整 Apple 目录") { Task { await model.readCatalog() } }.disabled(model.readingCatalog)
                if model.readingCatalog { ProgressView("读取目录…") }
                if let problem = model.catalogProblem { DevelopmentEnvironmentLoadError(problem: problem) { await model.readCatalog() } }
            }
            Section("全部版本（\(model.products.count)）") {
                if model.products.isEmpty && !model.readingCatalog { Text("尚未读取到产品。可刷新重试；不会使用自造的版本列表。").foregroundColor(.secondary) }
                ForEach(model.products, id: \.productID) { product in
                    VStack(alignment: .leading, spacing: 8) {
                        NavigationLink { DevelopmentEnvironmentProductView(model: model, initial: product) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("CLT \(product.version)").strikethrough(product.unsupportedReason != nil)
                                    if DevelopmentEnvironmentPolicy.isInstalled(product, in: model.toolchains.toolchains) {
                                        Label("已安装", systemImage: "checkmark").font(.caption)
                                    }
                                }
                                Text("SDK ≤ " + (product.newestSDK ?? "原生未设上限") + " · " + ByteCountFormatter.string(fromByteCount: product.size, countStyle: .file))
                                    .font(.caption).foregroundColor(.secondary)
                                Text("Swift " + (product.swiftRequirements?.version ?? (product.supportsSwift == true ? "可选" : "—")))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .disabled(product.unsupportedReason != nil)
                        if let reason = product.unsupportedReason { Text(reason).font(.footnote).foregroundColor(.secondary) }
                        if let reason = product.swiftUnavailableReason { Text("Swift：" + reason).font(.footnote).foregroundColor(.secondary) }
                    }
                }
            }
        }
        .navigationTitle("Apple Command Line Tools")
        .task { await model.readCatalog() }
        .refreshable { await model.readCatalog() }
    }
}

@MainActor struct DevelopmentEnvironmentProductView: View {
    @ObservedObject var model: DevelopmentEnvironmentModel
    let initial: ToolchainCatalogProduct
    @State private var swift: Bool
    @State private var auxiliary = false
    @State private var task: DevelopmentEnvironmentTaskItem?
    init(model: DevelopmentEnvironmentModel, initial: ToolchainCatalogProduct) {
        self.model = model; self.initial = initial
        _swift = State(initialValue: DevelopmentEnvironmentPolicy.canSelectSwift(initial))
    }
    private var product: ToolchainCatalogProduct { model.products.first { $0.productID == initial.productID } ?? initial }
    var body: some View {
        Form {
            Section("下载") {
                DevelopmentEnvironmentValue("版本", product.version)
                DevelopmentEnvironmentValue("Apple Product ID", product.productID)
                DevelopmentEnvironmentValue("下载大小", ByteCountFormatter.string(fromByteCount: product.size, countStyle: .file))
                DevelopmentEnvironmentValue("最高可读 SDK", product.newestSDK ?? "原生未设上限")
                if let reason = product.unsupportedReason { Text(reason).foregroundColor(.secondary) }
                if DevelopmentEnvironmentPolicy.isInstalled(product, in: model.toolchains.toolchains) { Label("此版本已按当前方案安装", systemImage: "checkmark.circle") }
            }
            Section("组件选择") {
                Toggle("C / C++ / Objective-C（必选）", isOn: .constant(true)).disabled(true)
                Toggle("Swift", isOn: Binding(get: { swift && DevelopmentEnvironmentPolicy.canSelectSwift(product) }, set: { swift = $0 }))
                    .disabled(!DevelopmentEnvironmentPolicy.canSelectSwift(product))
                if let reason = product.swiftUnavailableReason { Text(reason).font(.footnote).foregroundColor(.secondary) }
                if product.supportsSwift != true && product.swiftUnavailableReason == nil {
                    Text("原生目录未声明此产品可使用 Swift；不推断设备支持性。").font(.caption).foregroundColor(.secondary)
                }
                Toggle("辅助组件（auxiliary）", isOn: $auxiliary).disabled(!DevelopmentEnvironmentPolicy.canSetUp(product))
                if let requirements = product.swiftRequirements { DevelopmentEnvironmentSwiftRequirements(requirements: requirements) }
            }
            if let compatibility = product.compatibility { DevelopmentEnvironmentCompatibility(compatibility: compatibility) }
            Section {
                Button("安装所选组件，交由 runtime 确认…") {
                    Task {
                        guard DevelopmentEnvironmentPolicy.canSetUp(product) else { return }
                        task = await model.start(ToolchainSetupRequest(source: .appleCatalog(productID: product.productID),
                            components: DevelopmentEnvironmentPolicy.components(for: product, swift: swift, auxiliary: auxiliary)),
                            title: "CLT \(product.version) 安装")
                    }
                }.disabled(model.submitting || !DevelopmentEnvironmentPolicy.canSetUp(product))
                if model.submitting { ProgressView("等待 runtime 确认/受理…") }
                Text("此按钮不替代 runtime 的权限确认。安装是否成功仅以环境任务的真实终态为准。").font(.caption).foregroundColor(.secondary)
            }
            DevelopmentEnvironmentActionError(model: model)
        }
        .navigationTitle("CLT \(product.version)")
        .modifier(DevelopmentEnvironmentTaskSheet(model: model, selection: $task))
    }
}

struct DevelopmentEnvironmentSwiftRequirements: View {
    let requirements: SwiftToolchainRequirements
    var body: some View {
        DevelopmentEnvironmentValue("Swift 版本", requirements.version)
        DevelopmentEnvironmentValue("Swift 最低宿主", requirements.minimumHost)
        DevelopmentEnvironmentValue("Swift CPU 要求", requirements.cpuFeatures.joined(separator: ", "))
        if let basis = requirements.minimumHostBasis { DevelopmentEnvironmentValue("最低宿主依据", basis) }
        if let hosts = requirements.verifiedHosts { DevelopmentEnvironmentValue("已验证宿主", hosts.joined(separator: ", ")) }
    }
}
