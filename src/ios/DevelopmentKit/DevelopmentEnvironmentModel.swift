// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

struct DevelopmentEnvironmentTaskItem: Identifiable {
    var id: String { handle.taskID.rawValue }
    let handle: TaskHandle
    let title: String
}

@MainActor final class DevelopmentEnvironmentModel: ObservableObject {
    @Published private(set) var toolchains = ToolchainStatusResponse()
    @Published private(set) var sdks = SDKListResponse()
    @Published private(set) var products: [ToolchainCatalogProduct] = []
    @Published private(set) var tasks: [DevelopmentEnvironmentTaskItem] = []
    @Published private(set) var refreshing = false
    @Published private(set) var readingCatalog = false
    @Published private(set) var readingSources = false
    @Published private(set) var submitting = false
    @Published private(set) var statusProblem: String?
    @Published private(set) var hasReadToolchains = false
    /// Native project creation uses registry.defaultID, otherwise the FIRST
    /// registry item (not the UI's version-sorted list). Never invent a default.
    var effectiveNewProjectToolchainID: String? { toolchains.defaultID ?? toolchains.toolchains.first?.id }
    @Published private(set) var sdkProblem: String?
    @Published private(set) var catalogProblem: String?
    @Published private(set) var sourceProblem: String?
    @Published var actionProblem: String?
    @Published private(set) var lastRead: Date?
    private var observers: [String: DevelopmentEnvironmentTaskModel] = [:]

    init() {
        tasks = DevelopmentTaskStore.shared.tasks.filter { $0.handle.kind == .environment }
            .map { DevelopmentEnvironmentTaskItem(handle: $0.handle, title: $0.title) }
    }

    var sortedToolchains: [ToolchainRecord] {
        toolchains.toolchains.sorted {
            let order = $0.version.compare($1.version, options: .numeric)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedDescending
        }
    }
    var sortedSDKs: [SDKRecord] { sdks.sdks.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending } }
    var sourceRows: [DevelopmentEnvironmentSource] { DevelopmentEnvironmentSource.rows(sdks.sources ?? []) }

    /// Separate failures retain the last successful records; nothing is inferred installed.
    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let value = try await DevelopmentAPI.send(ToolchainStatusRequest())
            try Task.checkCancellation()
            toolchains = value; statusProblem = nil; hasReadToolchains = true
            register(value.activeTasks, title: "工具链任务")
        } catch { if !Task.isCancelled { statusProblem = Self.message(error) } }
        guard !Task.isCancelled else { return }
        do {
            let value = try await DevelopmentAPI.send(SDKListRequest(includeSources: true))
            try Task.checkCancellation()
            // A cheap installed-list refresh must not erase branches read from the catalog.
            let previous = sourceRows
            var updated = value
            updated.sources = DevelopmentEnvironmentSource.rows(value.sources ?? []).map { row in
                var source = row.source
                if let old = previous.first(where: { $0.id == row.id })?.source {
                    source.branches = old.branches; source.problem = old.problem
                }
                return source
            }
            sdks = updated; sdkProblem = nil
            register(value.activeTasks, title: "SDK 导入任务")
        } catch { if !Task.isCancelled { sdkProblem = Self.message(error) } }
        if !Task.isCancelled { lastRead = Date() }
    }
    func readCatalog() async {
        guard !readingCatalog else { return }
        readingCatalog = true
        defer { readingCatalog = false }
        do {
            let value = try await DevelopmentAPI.send(ToolchainCatalogRequest())
            try Task.checkCancellation()
            products = value.products.sorted {
                let order = $0.version.compare($1.version, options: .numeric)
                return order == .orderedSame ? $0.productID < $1.productID : order == .orderedDescending
            }
            catalogProblem = nil
        } catch { if !Task.isCancelled { catalogProblem = Self.message(error) } }
    }
    func readSources() async {
        guard !readingSources else { return }
        readingSources = true
        defer { readingSources = false }
        do {
            let value = try await DevelopmentAPI.send(SDKListRequest(includeSources: true, readSources: true))
            try Task.checkCancellation()
            sdks = value; sourceProblem = nil; sdkProblem = nil
            register(value.activeTasks, title: "SDK 导入任务")
        } catch { if !Task.isCancelled { sourceProblem = Self.message(error) } }
    }
    func register(_ handles: [TaskHandle], title: String) {
        for handle in handles { _ = register(handle, title: title) }
    }
    @discardableResult func register(_ handle: TaskHandle, title: String) -> DevelopmentEnvironmentTaskItem {
        if let item = tasks.first(where: { $0.id == handle.taskID.rawValue }) { return item }
        let item = DevelopmentEnvironmentTaskItem(handle: handle, title: title)
        DevelopmentTaskStore.shared.add(handle, title: title, projectID: nil)
        tasks.insert(item, at: 0)
        tasks = Array(tasks.prefix(100))
        return item
    }
    func observer(for item: DevelopmentEnvironmentTaskItem) -> DevelopmentEnvironmentTaskModel {
        if let value = observers[item.id] { return value }
        let value = DevelopmentEnvironmentTaskModel(handle: item.handle)
        observers[item.id] = value
        return value
    }
    /// A failed start is not retried automatically: reconcile status before a new mutation.
    func start<R: OperationRequest>(_ request: R, title: String) async -> DevelopmentEnvironmentTaskItem? where R.Response == TaskHandle {
        await action { self.register(try await DevelopmentAPI.send(request), title: title) }
    }
    func acknowledge<R: OperationRequest>(_ request: R) async where R.Response == Acknowledged {
        let success: Bool? = await action { _ = try await DevelopmentAPI.send(request); return true }
        if success == true { await refresh() }
    }
    func action<T>(_ work: () async throws -> T) async -> T? {
        guard !submitting else { return nil }
        submitting = true; actionProblem = nil
        defer { submitting = false }
        do { return try await work() }
        catch { actionProblem = Self.message(error); return nil }
    }
    static func message(_ error: Error) -> String {
        if let native = error as? ApelinError {
            return native.code.rawValue + ": " + native.message
        }
        return error.localizedDescription
    }
}


extension DevelopmentEnvironmentModel {
    /// One bounded host preparation step. The real worker task has its own
    /// progress sheet; after it finishes the user/assistant runs this again to
    /// re-read the registry instead of assuming the task produced a compiler.
    func prepareAutomatically(swift: Bool) async -> DevelopmentEnvironmentTaskItem? {
        guard !submitting else { return nil }
        submitting = true
        defer { submitting = false }
        do {
            let result = try await DevelopmentAPI.sendRaw(operation: "environmentPrepare", payload: ["swift": swift])
            if let taskID = result["taskID"] as? String {
                let handle = TaskHandle(taskID: TaskID(taskID), kind: .environment)
                let saved = DevelopmentTaskStore.shared.add(handle, title: "自动准备工具链与 SDK")
                actionProblem = nil
                return DevelopmentEnvironmentTaskItem(handle: handle, title: saved.title)
            }
            if result["ready"] as? Bool == true { actionProblem = nil }
            else {
                actionProblem = (result["message"] as? String ?? "环境尚未就绪。")
                    + "\n" + String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
            }
            await refresh()
        } catch { actionProblem = Self.message(error) }
        return nil
    }
}
