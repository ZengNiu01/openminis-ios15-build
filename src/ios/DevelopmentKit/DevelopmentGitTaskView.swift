// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Foundation
import ApelinCore
import ApelinProtocol

/// Shared by Git and distribution. Only observes a native handle; never resubmits work.
@MainActor final class DevelopmentGitTaskModel: ObservableObject {
    let handle: TaskHandle
    @Published var state = "queued"
    @Published var progress = DevelopmentNativeTaskProgress()
    @Published var stopRequested = false
    @Published var lines: [String] = []
    @Published var result: JSONValue?
    @Published var artifact: BuildArtifact?
    @Published var observing = false
    @Published var finished = false
    @Published var failure: String?
    private var cursor = EventSeq.start
    private var generation = 0
    init(handle: TaskHandle) { self.handle = handle }

    func pauseObservation() { generation += 1; observing = false }

    func observe() async {
        guard !observing, !finished else { return }
        let epoch = generation
        observing = true
        failure = nil
        defer { if generation == epoch { observing = false } }
        do {
            while !Task.isCancelled && generation == epoch {
                let batch: TaskEventBatch
                if handle.kind == .build || handle.kind == .install {
                    batch = try await DevelopmentAPI.send(BuildAttachRequest(taskID: handle.taskID, afterSeq: cursor, waitMilliseconds: 10000))
                } else {
                    batch = try await DevelopmentAPI.send(EnvironmentAttachRequest(taskID: handle.taskID, afterSeq: cursor, waitMilliseconds: 10000))
                }
                guard generation == epoch, !Task.isCancelled else { return }
                guard batch.taskID == handle.taskID, batch.lastSeq >= cursor, !batch.finished || batch.state.isTerminal else { throw MinisDevFailure(code: "invalid_task", message: "任务标识、游标或终态不一致。") }
                var expected = cursor
                for event in batch.events where event.seq > cursor {
                    guard event.seq == expected.next else { throw MinisDevFailure(code: "event_gap", message: "事件有缺口，批次未提交。") }; expected = event.seq
                }
                guard expected == batch.lastSeq else { throw MinisDevFailure(code: "event_gap", message: "事件游标未完整交付。") }
                for event in batch.events where event.seq > cursor {
                    progress.apply(event)
                    lines.append("\(event.seq)  \(event.kind)  \(DevelopmentGitJSON.text(event.payload))")
                    if lines.count > 800 { lines.removeFirst(lines.count - 800) }
                    if event.kind == "artifact", let value = event.payload {
                        artifact = try? value.decode(BuildArtifact.self)
                    }
                    if event.kind == "result" { result = event.payload }
                    if event.kind == "state", let value = event.payload?["result"] { result = value }
                }
                cursor = batch.lastSeq
                state = batch.state.rawValue
                if batch.finished { finished = true; return }
                if batch.events.isEmpty { try await Task.sleep(nanoseconds: 250_000_000) }
            }
        } catch is CancellationError {
            // Dismissing the view stops observation, not the submitted native work.
        } catch {
            guard generation == epoch else { return }
            failure = "观察中断，任务结果未知。请重新连接此任务，不要重复提交。\n" + DevelopmentGitJSON.error(error)
        }
    }

    func stop() async {
        guard !stopRequested, !finished else { return }
        do {
            if handle.kind == .build || handle.kind == .install {
                _ = try await DevelopmentAPI.send(BuildCancelRequest(taskID: handle.taskID))
            } else {
                _ = try await DevelopmentAPI.send(EnvironmentCancelRequest(taskID: handle.taskID))
            }
            stopRequested = true
        } catch { failure = DevelopmentGitJSON.error(error) }
    }
}

/// Read-only formatting. Never formats credential request payloads.
enum DevelopmentGitJSON {
    static func text<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONCoding.encode(value),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return "" }
        return textObject(object)
    }
    static func textObject(_ object: Any) -> String {
        let clean = redact(object)
        guard let data = try? JSONSerialization.data(withJSONObject: clean, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func redact(_ object: Any) -> Any {
        if let values = object as? [String: Any] {
            return values.mapValues { value in redact(value) }.reduce(into: [String: Any]()) { result, item in
                let name = item.key.lowercased()
                result[item.key] = ["token", "password", "passcode", "secret", "authorization", "apikey", "api_key", "access_token", "refresh_token"].contains(name) ? "[redacted]" : item.value
            }
        }
        if let values = object as? [Any] { return values.map(redact) }
        if let text = object as? String { return scrub(text) }
        return object
    }
    static func scrub(_ text: String) -> String {
        var result = text.replacingOccurrences(of: #"https?://[^\s/@]+:[^\s/@]+@"#, with: "https://[redacted]@", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?i)(bearer\s+|(?:token|password|api[_-]?key|access_token)\s*[:=]\s*)[^\s,;\"}]+"#, with: "$1[redacted]", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\b(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+)\b"#, with: "[redacted]", options: .regularExpression)
        // Native tools and the linker still speak English. Translate the
        // user-facing diagnostics Minis shows in task cards and logs.
        for (english, chinese) in [
            ("-undefined dynamic_lookup is deprecated on iOS", "-undefined dynamic_lookup 在 iOS 上已弃用"),
            ("No saved sign-in", "没有已保存的登录记录"),
            ("Unable to read the saved sign-in", "无法读取已保存的登录记录"),
            ("the linker bound the", "链接器在未启用指针认证的情况下绑定了"),
        ] {
            result = result.replacingOccurrences(of: english, with: chinese)
        }
        result = result.replacingOccurrences(
            of: #"version (\S+) was already packaged for (\S+) on (\S+): publish or share that package as it is; raise the version the build script writes only to ship a change, so package managers offer it as an update"#,
            with: "版本 $1 已在 $2 于 $3 打包：请直接发布或分享该包；只有要发布改动时才提高构建脚本写入的版本号，包管理器才会作为更新提供。",
            options: .regularExpression)
        return result
    }
    static func error(_ error: Error) -> String { scrub(error.localizedDescription) }
}

@MainActor struct DevelopmentGitTaskView: View {
    @StateObject private var model: DevelopmentGitTaskModel
    @State private var confirmStop = false
    @State private var showLog = false
    let presentation: DevelopmentTaskPresentation
    /// The distribution page runs projectCheck BEFORE submitting buildStart.
    /// Mark that local check as done so the stage list does not claim it is
    /// still waiting while the native script already runs.
    let precheckCompleted: Bool
    var onResult: ((JSONValue?, BuildArtifact?) -> Void)?
    init(handle: TaskHandle, presentation: DevelopmentTaskPresentation = .general,
         precheckCompleted: Bool = false, onResult: ((JSONValue?, BuildArtifact?) -> Void)? = nil) {
        _model = StateObject(wrappedValue: DevelopmentGitTaskModel(handle: handle))
        self.onResult = onResult
        self.presentation = presentation
        self.precheckCompleted = precheckCompleted
    }
    var body: some View {
        List {
            DevelopmentNativeTaskProgressPanel(progress: model.progress,
                presentation: presentation == .general && model.handle.kind == .build ? .build : presentation,
                state: model.state, finished: model.finished, observing: model.observing,
                precheckCompleted: precheckCompleted)
            Section("任务操作") {
                if let failure = model.failure { Text(failure).foregroundColor(.red).textSelection(.enabled) }
                if !model.observing && !model.finished {
                    Button("重新连接同一任务") { Task { await model.observe() } }
                }
                Button("查看日志") { showLog = true }
                if !model.finished {
                    Button(model.stopRequested ? "已请求停止，等待原生结果" : "停止任务…", role: .destructive) { confirmStop = true }
                        .disabled(model.stopRequested)
                }
                Text("关闭页面只暂停观察，不取消已提交任务；重新连接不会重复提交构建或发布。")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("任务标识") {
                    Text(model.handle.taskID.rawValue).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .navigationTitle(presentation == .general && model.handle.kind == .build ? "构建进度" : presentation.title)
        .sheet(isPresented: $showLog) {
            MinisNavigationStack { DevelopmentNativeTaskLog(taskID: model.handle.taskID.rawValue, lines: model.lines) }
        }
        .task { await model.observe() }
        .onDisappear { model.pauseObservation() }
        .onChange(of: model.finished) { complete in
            if complete && model.state == TaskState.succeeded.rawValue {
                onResult?(model.result, model.artifact)
                Task { await DevelopmentWorkspaceStore.shared.reload() }
            }
        }
        .confirmationDialog("确认停止此原生任务？", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("停止", role: .destructive) { Task { await model.stop() } }
        } message: { Text("停止请求仍须运行时确认；取消观察不会撤销已经完成的远程修改。") }
    }
}


// MARK: - Apelin-style native task presentation

/// Layout follows DistributionBuildController / EnvironmentTaskProgress:
/// stable stage rows, real per-stage counts, explicit outcome, log on demand.
/// A stage name alone is activity, never an invented completion percentage.
enum DevelopmentTaskPresentation: String {
    case build, repositoryPublish, githubRelease, general
    var title: String {
        switch self {
        case .build: return "构建进度"
        case .repositoryPublish: return "发布到软件源"
        case .githubRelease: return "发布 GitHub Release"
        case .general: return "任务进度"
        }
    }
    var stages: [String] {
        switch self {
        case .build: return ["check", "compile", "link", "sign", "package", "verify"]
        case .repositoryPublish: return ["fetching", "preparing", "pushing"]
        case .githubRelease: return ["fetching", "checking", "uploading", "releasing"]
        case .general: return []
        }
    }
}

struct DevelopmentNativeTaskProgress {
    var stage: String?
    var reached: [String] = []
    var completed: Double?
    var total: Double?
    var detail: String?
    var warnings: [String] = []
    var failureMessage: String?
    var result: JSONValue?
    var fraction: Double? {
        guard let completed, let total, completed.isFinite, total.isFinite, total > 0 else { return nil }
        return min(1, max(0, completed / total))
    }
    mutating func apply(_ event: TaskEvent) {
        let payload = event.payload
        if ["stage", "progress"].contains(event.kind), let next = payload?["stage"]?.stringValue {
            if stage != next { stage = next; completed = nil; total = nil; detail = nil }
            if !reached.contains(next) { reached.append(next) }
        }
        if event.kind == "progress" {
            completed = payload?["completed"]?.doubleValue.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            total = payload?["total"]?.doubleValue.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            detail = payload?["detail"]?.stringValue.map(DevelopmentGitJSON.scrub)
        }
        if event.kind == "warning" || event.kind == "diagnostic" {
            if let message = payload?["message"]?.stringValue {
                let clean = DevelopmentGitJSON.scrub(message)
                if payload?["severity"]?.stringValue == "error" { failureMessage = clean }
                else if !warnings.contains(clean) { warnings.append(clean); warnings = Array(warnings.suffix(50)) }
            }
        }
        if event.kind == "result" { result = payload }
        if event.kind == "state" {
            if let output = payload?["result"] { result = output }
            if let message = payload?["message"]?.stringValue { failureMessage = DevelopmentGitJSON.scrub(message) }
            else if let message = payload?["error"]?["message"]?.stringValue { failureMessage = DevelopmentGitJSON.scrub(message) }
        }
    }
    static func stageTitle(_ stage: String) -> String {
        switch stage {
        case "check", "checking": return "检查条件"
        case "prepare", "preparing": return "准备文件"
        case "compile", "compiling", "clang", "swift": return "编译源码"
        case "link", "linking": return "链接"
        case "sign", "signing": return "签名"
        case "package", "packaging": return "打包"
        case "verify", "verifying": return "校验安装包"
        case "script": return "运行构建脚本"
        case "fetching": return "获取仓库"
        case "downloading": return "下载"
        case "extracting": return "解压"
        case "adapting": return "适配工具链"
        case "installing": return "安装"
        case "validating": return "运行自检"
        case "inspecting": return "检查 SDK"
        case "registering": return "登记 SDK"
        case "sdk": return "准备兼容 SDK"
        case "pushing": return "推送软件源"
        case "publishing": return "发布"
        case "uploading": return "上传安装包"
        case "releasing": return "完成 Release"
        default: return "原生阶段：" + stage
        }
    }
    static func stateTitle(_ state: String, finished: Bool) -> String {
        // succeeded is not complete until the terminal batch has been drained.
        if state == "succeeded" && !finished { return "正在收取最终结果" }
        switch state {
        case "queued": return "等待执行"
        case "running": return "正在执行"
        case "waitingForApproval": return "等待确认"
        case "succeeded": return "已完成"
        case "failed": return "任务失败"
        case "cancelled": return "已取消"
        case "interrupted": return "任务中断"
        default: return state
        }
    }
}

struct DevelopmentNativeTaskProgressPanel: View {
    let progress: DevelopmentNativeTaskProgress
    let presentation: DevelopmentTaskPresentation
    let state: String
    let finished: Bool
    let observing: Bool
    let precheckCompleted: Bool
    init(progress: DevelopmentNativeTaskProgress, presentation: DevelopmentTaskPresentation,
         state: String, finished: Bool, observing: Bool, precheckCompleted: Bool = false) {
        self.progress = progress
        self.presentation = presentation
        self.state = state
        self.finished = finished
        self.observing = observing
        self.precheckCompleted = precheckCompleted
    }
    private var stages: [String] {
        // Script builds keep their actual stages rather than a fake compile step.
        if presentation == .build && progress.reached.contains("script") {
            return ["check", "script", "verify"] + progress.reached.filter { !["check", "script", "verify"].contains($0) }
        }
        return presentation.stages + progress.reached.filter { !presentation.stages.contains($0) }
    }
    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: finished ? (state == "succeeded" ? "checkmark.circle.fill" : "exclamationmark.circle.fill") : "hammer.circle")
                    .font(.system(size: 32)).foregroundColor(finished ? (state == "succeeded" ? .green : .orange) : .accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(DevelopmentNativeTaskProgress.stateTitle(state, finished: finished)).font(.headline)
                    Text(progress.stage.map(DevelopmentNativeTaskProgress.stageTitle) ?? "等待原生任务返回进度")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if observing && !finished { ProgressView() }
            }.padding(.vertical, 8)
            if !finished, let fraction = progress.fraction {
                ProgressView(value: fraction)
                if let completed = progress.completed, let total = progress.total {
                    Text("\(completed.formatted(.number.precision(.fractionLength(0)))) / \(total.formatted(.number.precision(.fractionLength(0))))")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            } else if !finished {
                Text("此阶段未提供总量，按实际事件更新，不估算完成百分比。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let detail = progress.detail, !detail.isEmpty { Text(detail).font(.caption).textSelection(.enabled) }
        } header: { Text(presentation.title) }
        if !stages.isEmpty {
            Section("执行阶段") {
                ForEach(stages, id: \.self) { stage in
                    let visited = progress.reached.contains(stage)
                        || (stage == "check" && precheckCompleted)
                    let current = stage == progress.stage
                    HStack(spacing: 12) {
                        if current && !finished && observing { ProgressView().frame(width: 20) }
                        else {
                            Image(systemName: current && finished && state != "succeeded" ? "exclamationmark.circle" : (current && !finished ? "circle.dotted" : (visited ? "checkmark.circle.fill" : "circle")))
                                .foregroundColor(current && finished && state != "succeeded" ? .orange : (visited ? .accentColor : .secondary))
                                .frame(width: 20)
                        }
                        Text(DevelopmentNativeTaskProgress.stageTitle(stage))
                            .foregroundStyle(visited ? .primary : .secondary)
                        Spacer()
                        if !visited { Text(finished ? "未执行" : "等待").font(.caption).foregroundStyle(.secondary) }
                    }.padding(.vertical, 4)
                }
            }
        }
        if let failure = progress.failureMessage {
            Section(state == "succeeded" ? "结果说明" : "原生诊断") { Text(failure).foregroundColor(.orange).textSelection(.enabled) }
        }
        if !progress.warnings.isEmpty {
            Section("提示") {
                ForEach(Array(progress.warnings.enumerated()), id: \.offset) { _, warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        if finished, let result = progress.result {
            Section("结果") {
                if let repository = result["repository"]?.stringValue { MinisLabeledContent("仓库", value: DevelopmentGitJSON.scrub(repository)) }
                if let commit = result["commit"]?.stringValue { Text("提交 " + commit).font(.caption.monospaced()).textSelection(.enabled) }
                if let tag = result["tag"]?.stringValue { MinisLabeledContent("版本标签", value: tag) }
                if state == "succeeded", let address = result["url"]?.stringValue,
                   let url = URL(string: address), url.scheme == "https", url.user == nil, url.password == nil {
                    Link("打开发布结果", destination: url)
                }
                DisclosureGroup("结果详情") { Text(DevelopmentGitJSON.text(result)).font(.caption.monospaced()).textSelection(.enabled) }
            }
        }
    }
}

struct DevelopmentNativeTaskLog: View {
    let taskID: String
    let lines: [String]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(taskID).font(.caption2).foregroundStyle(.secondary)
                Text(lines.isEmpty ? "尚无日志事件" : lines.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(16)
        }.navigationTitle("任务日志")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
    }
}
