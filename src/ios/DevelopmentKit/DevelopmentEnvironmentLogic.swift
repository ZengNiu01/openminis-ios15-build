// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import ApelinCore
import ApelinProtocol

/// Native policy only. A missing capability is not guessed from an OS/build flag.
enum DevelopmentEnvironmentPolicy {
    static func canSetUp(_ product: ToolchainCatalogProduct) -> Bool { product.unsupportedReason == nil }
    static func canSelectSwift(_ product: ToolchainCatalogProduct) -> Bool {
        canSetUp(product) && product.supportsSwift == true && product.swiftUnavailableReason == nil
    }
    static func components(for product: ToolchainCatalogProduct, swift: Bool, auxiliary: Bool) -> [ToolchainComponentKind] {
        var result: [ToolchainComponentKind] = [.c]
        if swift && canSelectSwift(product) { result.append(.swift) }
        if auxiliary { result.append(.auxiliary) }
        return result
    }
    static func isInstalled(_ product: ToolchainCatalogProduct, in records: [ToolchainRecord]) -> Bool {
        records.contains { record in
            !record.predatesCurrentRetarget && record.origin?.split(separator: " ").first.map(String.init) == product.productID
                && (product.supportsSwift != true || record.components.contains { $0.kind == .swift && $0.selfCheckPassed == true })
        }
    }
    static func compatibleSDKs(for record: ToolchainRecord, in sdks: [SDKRecord]) -> [SDKRecord] {
        sdks.filter { SDKVersionLimit.allows(sdkVersion: $0.version, newestSDK: record.newestSDK) }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
    }
    static func versionName(branch: String, prefix: String) -> String {
        let name = branch.hasPrefix(prefix) ? String(branch.dropFirst(prefix.count)) : branch
        return name.lowercased().hasPrefix("iphoneos") ? String(name.dropFirst(8)) : name
    }
    static func canonicalName(branch: String, prefix: String) -> String {
        branch.hasPrefix(prefix) ? String(branch.dropFirst(prefix.count)) : branch
    }
    static func validateHTTPS(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: value), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, !value.contains("\0") else { return nil }
        return value
    }
}

struct DevelopmentEnvironmentSource: Identifiable {
    let id: String
    let source: SDKSourceStatus
    static func rows(_ sources: [SDKSourceStatus]) -> [Self] {
        var occurrences: [String: Int] = [:]
        return sources.map { source in
            let key = source.url + "\u{1f}" + source.branchPrefix
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            return Self(id: key + "\u{1f}" + String(occurrence), source: source)
        }
    }
}

struct DevelopmentEnvironmentField: Identifiable, Equatable {
    let id: String
    let value: String
    /// Keeps unknown native fields visible without making the main UI a JSON dump.
    static func flatten(_ value: JSONValue?, prefix: String = "") -> [Self] {
        guard let value else { return [] }
        switch value {
        case let .object(fields):
            if fields.isEmpty { return [Self(id: prefix.isEmpty ? "$" : prefix, value: "{}（空对象）")] }
            return fields.keys.sorted().flatMap { key in
                let escaped = key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
                return flatten(fields[key], prefix: prefix + "/" + escaped)
            }
        case let .array(values):
            if values.isEmpty { return [Self(id: prefix.isEmpty ? "$" : prefix, value: "[]（空数组）")] }
            return values.enumerated().flatMap { index, item in flatten(item, prefix: prefix + "/\(index)") }
        case let .string(text): return [Self(id: prefix, value: text)]
        case let .number(number): return [Self(id: prefix, value: String(number))]
        case let .bool(flag): return [Self(id: prefix, value: flag ? "true" : "false")]
        case .null: return [Self(id: prefix, value: "null")]
        }
    }
}

struct DevelopmentEnvironmentTaskSnapshot {
    let taskID: TaskID
    private(set) var cursor: EventSeq = .start
    private(set) var state: TaskState = .queued
    private(set) var finished = false
    private(set) var stage: String?
    private(set) var phase: String?
    private(set) var completed: Double?
    private(set) var total: Double?
    private(set) var detail: String?
    private(set) var message: String?
    private(set) var warnings: [String] = []
    private(set) var events: [TaskEvent] = []
    private(set) var omittedEvents = 0
    private(set) var toolchain: ToolchainRecord?
    private(set) var sdk: SDKRecord?
    private(set) var exported: TransferExport?
    var fraction: Double? {
        guard let completed, let total, total > 0, completed.isFinite, total.isFinite else { return nil }
        return min(1, max(0, completed / total))
    }
    var countsBytes: Bool {
        ["downloading", "fetching", "extracting", "reading", "hashing", "packing", "verifying"].contains(stage == "sdk" ? phase ?? "" : stage ?? "")
    }
    /// No cursor skip on malformed/gapped replies. Retry can safely reattach at cursor.
    mutating func apply(_ batch: TaskEventBatch) throws {
        guard batch.taskID == taskID, batch.lastSeq >= cursor else { throw DevelopmentEnvironmentError.invalidBatch }
        var next = self
        for event in batch.events.sorted(by: { $0.seq < $1.seq }) where event.seq > next.cursor {
            guard event.seq.rawValue == next.cursor.rawValue + 1 else { throw DevelopmentEnvironmentError.sequenceGap }
            next.receive(event)
            next.cursor = event.seq
        }
        guard next.cursor == batch.lastSeq, !batch.finished || batch.state.isTerminal else {
            throw DevelopmentEnvironmentError.invalidBatch
        }
        next.state = batch.state
        next.finished = batch.finished && batch.state.isTerminal
        self = next
    }
    private mutating func receive(_ event: TaskEvent) {
        events.append(event)
        if events.count > 2000 { events.removeFirst(); omittedEvents += 1 }
        let payload = event.payload
        if event.kind == "stage" || event.kind == "progress" {
            if let name = payload?["stage"]?.stringValue, name != stage {
                stage = name; completed = nil; total = nil; detail = nil; phase = nil
            }
            if event.kind == "progress" {
                completed = payload?["completed"]?.doubleValue
                total = payload?["total"]?.doubleValue
                phase = payload?["phase"]?.stringValue
                detail = payload?["detail"]?.stringValue
            }
        }
        if event.kind == "warning", let text = payload?["message"]?.stringValue { warnings.append(text) }
        if event.kind == TaskEvent.stateKind {
            if let raw = payload?["state"]?.stringValue, let value = TaskState(rawValue: raw) { state = value }
            message = payload?["message"]?.stringValue
        }
        // Self-test's result is in final state.result, setup/import also emit result.
        let result = event.kind == "result" ? payload : payload?["result"]
        if let value = result?["toolchain"], let record = try? value.decode(ToolchainRecord.self) { toolchain = record }
        if let value = result?["sdk"], let record = try? value.decode(SDKRecord.self) { sdk = record }
        if let value = result?["export"], let record = try? value.decode(TransferExport.self) { exported = record }
    }
}

enum DevelopmentEnvironmentError: LocalizedError {
    case invalidBatch, sequenceGap, invalidFile, invalidURL
    var errorDescription: String? {
        switch self {
        case .invalidBatch: return "原生任务批次与任务 ID、序号或终态不一致。未跳过事件；可重试监听。"
        case .sequenceGap: return "任务事件出现序号缺口。保留上一游标，请重试监听。"
        case .invalidFile: return "请选择可读取的普通归档文件，或与导入类型匹配的 .apetc / .apesdk 文件。"
        case .invalidURL: return "请输入不含用户名或密码的 HTTPS 地址。"
        }
    }
}
