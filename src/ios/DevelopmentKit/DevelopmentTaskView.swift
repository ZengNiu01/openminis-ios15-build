// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

struct DevelopmentSavedTask: Codable, Identifiable {
    let handle: TaskHandle
    let title: String
    let projectID: String?
    let created: Date
    var id: String { handle.taskID.rawValue }
}
@MainActor final class DevelopmentTaskStore: ObservableObject {
    static let shared = DevelopmentTaskStore()
    /// Saved records are only pointers into the daemon (id, title, project,
    /// time) — a few hundred bytes each — so the cap is about keeping the list
    /// scannable, not about storage. The oldest is dropped past this point.
    static let limit = 100
    static let storageKey = "developmentKit.tasks"
    @Published private(set) var tasks: [DevelopmentSavedTask] = []
    private init() {
        if let bytes = UserDefaults.standard.data(forKey: Self.storageKey), let saved = try? JSONCoding.decode([DevelopmentSavedTask].self, from: bytes) { tasks = saved }
    }
    @discardableResult func add(_ handle: TaskHandle, title: String, projectID: String? = nil) -> DevelopmentSavedTask {
        let task = DevelopmentSavedTask(handle: handle, title: title, projectID: projectID, created: Date())
        tasks.removeAll { $0.id == task.id }; tasks.insert(task, at: 0); tasks = Array(tasks.prefix(Self.limit))
        if let bytes = try? JSONCoding.encode(tasks) { UserDefaults.standard.set(bytes, forKey: Self.storageKey) }
        return task
    }

    /// Drops every saved record. The tasks themselves belong to the daemon, so
    /// this only clears what the centre can reopen — nothing is cancelled.
    func clear() {
        tasks.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.storageKey)
    }
}

@MainActor final class DevelopmentTaskModel: ObservableObject {
    let handle: TaskHandle
    @Published var lines: [String] = []
    @Published var artifacts: [BuildArtifact] = []
    @Published var loadEvidence: ConfirmLoadedResponse?
    @Published var state: TaskState = .queued
    @Published var progress = DevelopmentNativeTaskProgress()
    @Published var cursor = EventSeq.start
    @Published var finished = false
    @Published var following = false
    @Published var problem: String?
    init(_ handle: TaskHandle) { self.handle = handle }
    func follow() async {
        guard !following, !finished else { return }; following = true; problem = nil; defer { following = false }
        do {
            while !Task.isCancelled && !finished {
                let taskKey = handle.kind == .logStream ? "stream" : "taskID"
                let reply = try await DevelopmentAPI.sendRaw(operation: handle.attachOperation.rawValue,
                    payload: [taskKey: handle.taskID.rawValue, "afterSeq": cursor.rawValue, "waitMilliseconds": 20_000])
                try Task.checkCancellation()
                let batch = try JSONCoding.decode(TaskEventBatch.self, from: JSONSerialization.data(withJSONObject: reply))
                guard batch.taskID == handle.taskID, batch.lastSeq >= cursor else { throw MinisDevFailure(code: "invalid_task", message: "原生任务标识或事件游标不匹配。") }
                var expected = cursor
                for event in batch.events where event.seq > cursor {
                    guard event.seq == expected.next else { throw MinisDevFailure(code: "event_gap", message: "任务事件有缺口，批次未提交。") }
                    expected = event.seq
                }
                guard expected == batch.lastSeq, !batch.finished || batch.state.isTerminal else { throw MinisDevFailure(code: "invalid_task", message: "任务批次游标或终态不一致，批次未提交。") }
                for event in batch.events where event.seq > cursor {
                    progress.apply(event)
                    guard event.seq == cursor.next else { throw MinisDevFailure(code: "event_gap", message: "任务事件有缺口，请从当前 seq 恢复读取。") }
                    if event.kind == "artifact", let artifact = try event.payload?.decode(BuildArtifact.self) {
                        artifacts.removeAll { $0.artifactID == artifact.artifactID }; artifacts.append(artifact)
                    }
                    if event.kind == "state", handle.kind == .confirmLoaded, let evidence = try? ConfirmLoadedResponse.from(finalState: event) { loadEvidence = evidence }
                    let text = event.payload?["line"]?.stringValue ?? event.payload?["text"]?.stringValue ?? event.payload?["message"]?.stringValue ?? event.payload?["stage"]?.stringValue
                    if let text { lines.append(text) }
                    else if let payload = event.payload, let bytes = try? JSONCoding.encode(payload), let text = String(data: bytes, encoding: .utf8) { lines.append("[\(event.kind)] \(text)") }
                    cursor = event.seq
                }
                guard cursor == batch.lastSeq else { throw MinisDevFailure(code: "event_gap", message: "批次游标超出了已交付的事件。") }
                lines = Array(lines.suffix(2000)); state = batch.state; finished = batch.finished
                if !finished && batch.events.isEmpty { try await Task.sleep(nanoseconds: 200_000_000) }
            }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
    func cancel() async {
        do {
            let operation: String
            switch handle.kind { case .environment: operation = "environmentCancel"; case .confirmLoaded: operation = "confirmLoadedCancel"; case .build, .install: operation = "buildCancel"; default: throw MinisDevFailure(code: "unsupported", message: "此任务应在所属页面停止。") }
            _ = try await DevelopmentAPI.sendRaw(operation: operation, payload: ["taskID": handle.taskID.rawValue])
            lines.append("已提交停止请求，等待原生最终状态。")
        } catch { problem = error.localizedDescription }
    }
}

@MainActor struct DevelopmentTaskView: View {
    let task: DevelopmentSavedTask
    @StateObject private var model: DevelopmentTaskModel
    @State private var retry = 0
    @State private var nextTask: DevelopmentSavedTask?
    @State private var cancelConfirm = false
    @State private var showLog = false
    init(task: DevelopmentSavedTask) { self.task = task; _model = StateObject(wrappedValue: DevelopmentTaskModel(task.handle)) }
    var body: some View {
        List {
            DevelopmentNativeTaskProgressPanel(progress: model.progress,
                presentation: task.handle.kind == .build ? .build : .general,
                state: model.state.rawValue, finished: model.finished, observing: model.following)
            Section("任务操作") {
                Button("查看日志") { showLog = true }
                DisclosureGroup("任务标识") { Text(task.id).font(.caption.monospaced()).textSelection(.enabled) }
                Text("离开页面只暂停观察，可从任务历史恢复；不会重复提交构建或安装。")
                    .font(.caption).foregroundStyle(.secondary)
                if !model.finished { Button("停止远端任务…", role: .destructive) { cancelConfirm = true } }
            }
            if let problem = model.problem {
                Section("监听中断") { Text(problem).foregroundColor(.red); Button("从当前 seq 恢复") { retry += 1 } }
            }
            if let evidence = model.loadEvidence {
                Section("插件加载证据") {
                    Text(evidence.loaded ? "已观察到本次构建加载标记" : "未观察到本次构建加载标记")
                    ForEach(Array(evidence.evidence.enumerated()), id: \.offset) { _, item in Text("\(item.kind): \(item.detail)").foregroundColor(item.passed ? .primary : .secondary) }
                }
            }
            if !model.artifacts.isEmpty {
                Section("真实构建产物") {
                    ForEach(model.artifacts, id: \.artifactID) { artifact in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(artifact.packageID) · \(artifact.version)").font(.headline)
                            Text(artifact.digest).font(.caption2).textSelection(.enabled)
                            Text(artifact.bootstrap ?? "设备默认环境").font(.caption)
                            Button("检查并安装此产物…") { Task { await install(artifact) } }.disabled(!model.finished || model.state != .succeeded)
                            if let path = artifact.path, let url = shareURL(path, digest: artifact.digest) { MinisShareLink(item: url) { Label("分享安装包", systemImage: "square.and.arrow.up") } }
                            if let buildID = artifact.buildID { NavigationLink("确认插件加载") { DevelopmentLoadCheckView(buildID: buildID, projectID: artifact.projectID) } }
                        }
                    }
                }
            }

        }
        .navigationTitle(task.title)
        .sheet(isPresented: $showLog) {
            MinisNavigationStack { DevelopmentNativeTaskLog(taskID: task.id, lines: model.lines) }
        }
        .task(id: retry) { await model.follow() }
        .confirmationDialog("停止此远端任务？", isPresented: $cancelConfirm) { Button("停止任务", role: .destructive) { Task { await model.cancel() } } }
        .sheet(item: $nextTask) { task in MinisNavigationStack { DevelopmentTaskView(task: task) } }
    }
    private func shareURL(_ path: String, digest: String) -> URL? {
        let home = RoothideRoot.mobileHome(for: Bundle.main.bundlePath)
        let allowed = DataFolder(home: home).root.appendingPathComponent("Builds").path
        guard let root = CanonicalPath.resolve(allowed), let target = CanonicalPath.resolve(path), target.hasPrefix(root + "/") else { return nil }
        return try? DevelopmentDistributionArtifacts.verify(path: target, digest: digest)
    }
    private func install(_ artifact: BuildArtifact) async {
        do {
            let handle = try await DevelopmentAPI.send(InstallPackageRequest(artifactID: artifact.artifactID, digest: artifact.digest))
            nextTask = DevelopmentTaskStore.shared.add(handle, title: "安装 \(artifact.packageID)", projectID: artifact.projectID)
        } catch { model.problem = error.localizedDescription }
    }
}
