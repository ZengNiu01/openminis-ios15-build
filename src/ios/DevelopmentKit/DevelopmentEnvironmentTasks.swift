// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Foundation
import ApelinCore
import ApelinProtocol

@MainActor final class DevelopmentEnvironmentTaskModel: ObservableObject {
    let handle: TaskHandle
    @Published private(set) var snapshot: DevelopmentEnvironmentTaskSnapshot
    @Published private(set) var following = false
    @Published private(set) var problem: String?
    @Published private(set) var cancelPending = false
    @Published private(set) var cancelRequested = false
    @Published private(set) var cancelProblem: String?
    typealias Attacher = @MainActor (EnvironmentAttachRequest) async throws -> TaskEventBatch
    typealias Canceller = @MainActor (EnvironmentCancelRequest) async throws -> Acknowledged
    private let attach: Attacher
    private let cancel: Canceller
    private var followToken = UUID()

    init(handle: TaskHandle, attach: Attacher? = nil, cancel: Canceller? = nil) {
        self.handle = handle
        self.attach = attach ?? { request in try await DevelopmentAPI.send(request) }
        self.cancel = cancel ?? { request in try await DevelopmentAPI.send(request) }
        snapshot = DevelopmentEnvironmentTaskSnapshot(taskID: handle.taskID)
    }
    /// The caller's SwiftUI .task owns ONLY this long poll. No remote cancellation on exit.
    func follow() async {
        guard !snapshot.finished else { return }
        let token = UUID()
        followToken = token
        following = true; problem = nil
        defer { if followToken == token { following = false } }
        guard handle.kind == .environment else {
            problem = "返回的任务不是 environment 类型；未用错误的 attach 接口监听。"
            return
        }
        do {
            while !Task.isCancelled && !snapshot.finished {
                let batch = try await attach(EnvironmentAttachRequest(
                    taskID: handle.taskID, afterSeq: snapshot.cursor, waitMilliseconds: 20_000))
                try Task.checkCancellation()
                guard followToken == token else { return }
                try snapshot.apply(batch)
                if !snapshot.finished && batch.events.isEmpty {
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        } catch {
            if !Task.isCancelled && followToken == token { problem = DevelopmentEnvironmentModel.message(error) }
        }
    }
    func cancelRemote() async {
        guard !snapshot.finished, !cancelPending, !cancelRequested else { return }
        cancelPending = true; cancelProblem = nil
        defer { cancelPending = false }
        do {
            _ = try await cancel(EnvironmentCancelRequest(taskID: handle.taskID))
            cancelRequested = true // acknowledgement is NOT a cancelled terminal state
        } catch { cancelProblem = DevelopmentEnvironmentModel.message(error) }
    }
}

@MainActor struct DevelopmentEnvironmentTaskView: View {
    @ObservedObject var model: DevelopmentEnvironmentTaskModel
    let title: String
    var onFinish: () async -> Void
    @State private var retry = 0
    @State private var confirmCancel = false
    @State private var notified = false

    var body: some View {
        Form {
            Section("原生任务") {
                DevelopmentEnvironmentValue("任务", model.handle.taskID.rawValue)
                DevelopmentEnvironmentValue("状态", status)
                DevelopmentEnvironmentValue("已读取 seq", model.snapshot.cursor.description)
                if model.following { ProgressView("持续读取原生事件…") }
                if !model.snapshot.finished {
                    Text("离开此页只停止本地监听。远端任务继续运行，可从任务列表恢复；不会自动重试安装。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            if let stage = model.snapshot.stage {
                Section("当前阶段") {
                    DevelopmentEnvironmentValue("阶段", Self.stageName(stage))
                    if let phase = model.snapshot.phase { DevelopmentEnvironmentValue("子阶段", Self.stageName(phase)) }
                    if let fraction = model.snapshot.fraction { ProgressView(value: fraction) }
                    if let completed = model.snapshot.completed {
                        DevelopmentEnvironmentValue(model.snapshot.countsBytes ? "字节进度" : "完成数量", amount(completed) + (model.snapshot.total.map { " / " + amount($0) } ?? "（总量未知）"))
                    }
                    if let detail = model.snapshot.detail { Text(detail).font(.footnote).textSelection(.enabled) }
                }
            }
            if let message = model.snapshot.message {
                Section("原生结果说明") { Text(message).textSelection(.enabled) }
            }
            if let record = model.snapshot.toolchain {
                Section("工具链结果") {
                    DevelopmentEnvironmentValue("版本", record.version)
                    DevelopmentEnvironmentValue("记录 ID", record.id)
                    DevelopmentEnvironmentSelfTests(tests: record.selfTests ?? [])
                }
            }
            if let record = model.snapshot.sdk {
                Section("SDK 结果") {
                    DevelopmentEnvironmentValue("名称", record.canonicalName)
                    DevelopmentEnvironmentValue("版本", record.version)
                    DevelopmentEnvironmentValue("记录 ID", record.id)
                }
            }
            if let exported = model.snapshot.exported {
                Section("导出结果") {
                    DevelopmentEnvironmentValue("文件", exported.fileName)
                    DevelopmentEnvironmentValue("大小", ByteCountFormatter.string(fromByteCount: exported.size, countStyle: .file))
                    DevelopmentEnvironmentValue("SHA-256", exported.sha256)
                    DevelopmentEnvironmentValue("Exports 相对路径", exported.exportedPath)
                    if model.snapshot.finished && model.snapshot.state == .succeeded,
                       let url = DevelopmentEnvironmentFiles.shareURL(exported) {
                        MinisShareLink(item: url) { Label("分享导出文件", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            if !model.snapshot.warnings.isEmpty {
                Section("原生警告") {
                    ForEach(Array(model.snapshot.warnings.enumerated()), id: \.offset) { _, warning in Text(warning).font(.footnote) }
                }
            }
            if let problem = model.problem {
                Section("监听中断（不代表远端失败）") {
                    Text(problem).foregroundColor(.red)
                    Button("从当前 seq 重试监听") { retry += 1 }
                }
            }
            if let problem = model.cancelProblem { Section("停止请求失败") { Text(problem).foregroundColor(.red) } }
            Section("操作") {
                if !model.snapshot.finished {
                    Button(model.cancelRequested ? "已请求停止，等待原生终态" : "停止远端任务…", role: .destructive) { confirmCancel = true }
                        .disabled(model.cancelPending || model.cancelRequested)
                }
                NavigationLink("完整事件内容（不受信任的数据）") { eventLog }
                if model.snapshot.finished {
                    Text("仅在 finished=true 且原生 state 终止时确认完成。失败/取消后请返回刷新状态，再手动发起新的操作。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle(title)
        .task(id: retry) {
            await model.follow()
            if model.snapshot.finished && !notified { notified = true; await onFinish() }
        }
        .alert("停止远端任务？", isPresented: $confirmCancel) {
            Button("继续运行", role: .cancel) {}
            Button("请求停止", role: .destructive) { Task { await model.cancelRemote() } }
        } message: { Text("将发送 environmentCancel。收到确认后仍持续监听真实终态；离开页面不需要停止任务。") }
    }
    private var eventLog: some View {
        List {
            if model.snapshot.omittedEvents > 0 {
                Text("本页仅保留最近 2000 条事件，已有 \(model.snapshot.omittedEvents) 条移出本地显示；游标未回退。")
                    .font(.caption).foregroundColor(.secondary)
            }
            ForEach(model.snapshot.events, id: \.seq) { event in
                DisclosureGroup {
                    ForEach(DevelopmentEnvironmentField.flatten(event.payload)) { field in
                        DevelopmentEnvironmentValue(field.id, field.value)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("#\(event.seq.description)  \(event.kind)").font(.subheadline)
                        Text(event.time.formatted(date: .omitted, time: .standard)).font(.caption).foregroundColor(.secondary)
                    }
                }
            }
        }.navigationTitle("原生事件日志")
    }
    private var status: String {
        let value: String
        switch model.snapshot.state {
        case .queued: value = "排队中"
        case .running: value = "进行中"
        case .waitingForApproval: value = "等待原生批准"
        case .succeeded: value = "成功"
        case .failed: value = "失败"
        case .cancelled: value = "已取消"
        case .interrupted: value = "已中断"
        }
        return value + (model.snapshot.state.isTerminal && !model.snapshot.finished ? "（仍在读取剩余事件）" : "")
    }
    private func amount(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if model.snapshot.countsBytes && value >= 0 && value < Double(Int64.max) {
            return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
        }
        return value.formatted()
    }
    static func stageName(_ stage: String) -> String {
        ["sdk": "获取兼容 SDK", "downloading": "下载", "fetching": "获取", "extracting": "解包", "adapting": "适配 iOS", "packaging": "打包", "installing": "安装", "validating": "自检", "removing": "移除", "inspecting": "检查 SDK", "registering": "注册", "reading": "读取", "collecting": "收集", "hashing": "校验", "packing": "写出归档", "verifying": "验证", "ready": "准备就绪"][stage] ?? stage
    }
}
