// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentDiagnosticsView: View {
    var projectID: String? = nil
    @State private var process = ""
    @State private var subsystem = ""
    @State private var contains = ""
    @State private var level = "default"
    @State private var reports: [CrashReportSummary] = []
    @State private var task: DevelopmentSavedTask?
    @State private var problem: String?
    @State private var busy = false
    var body: some View {
        List {
            Section("统一日志") {
                TextField("进程名称（可选）", text: $process).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                TextField("subsystem / 包 ID（可选）", text: $subsystem).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                TextField("消息包含（可选）", text: $contains)
                Picker("最低等级", selection: $level) { ForEach(["debug", "info", "default", "error", "fault"], id: \.self) { Text($0).tag($0) } }
                Button("读取 30 秒原生日志") { Task { await startLog() } }.disabled(busy)
            }
            Section("崩溃报告") {
                Button("刷新崩溃列表") { Task { await loadCrashes() } }.disabled(busy)
                ForEach(reports, id: \.id) { report in
                    NavigationLink { DevelopmentCrashView(report: report, projectID: projectID) } label: {
                        VStack(alignment: .leading) { Text(report.process); Text(report.date, style: .date).font(.caption); if let exception = report.exceptionType { Text(exception).font(.caption).foregroundColor(.secondary) } }
                    }
                }
            }
            if busy { ProgressView("读取原生诊断…") }
            if let problem { Text(problem).foregroundColor(.red).textSelection(.enabled) }
        }
        .navigationTitle("原生诊断")
        .sheet(item: $task) { task in MinisNavigationStack { DevelopmentTaskView(task: task) } }
        .task { await loadCrashes() }
    }
    private func loadCrashes() async {
        busy = true; defer { busy = false }
        do { reports = try await DevelopmentAPI.send(CrashListRequest(process: process.isEmpty ? nil : process)).reports; problem = nil } catch { problem = error.localizedDescription }
    }
    private func startLog() async {
        busy = true; defer { busy = false }
        do {
            let filter = LogFilter(subsystem: subsystem.isEmpty ? nil : subsystem, process: process.isEmpty ? nil : process, level: level, limit: 1000, messageContains: contains.isEmpty ? nil : contains, windowSeconds: 30)
            let batch = try await DevelopmentAPI.send(LogStreamRequest(filter: filter, waitMilliseconds: 0))
            // Replays from zero; even events included in the opening batch are retained by the host.
            task = DevelopmentTaskStore.shared.add(TaskHandle(taskID: batch.taskID, kind: .logStream), title: "统一日志", projectID: projectID)
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

@MainActor private struct DevelopmentCrashView: View {
    let report: CrashReportSummary
    let projectID: String?
    @State private var source = ""
    @State private var symbols: CrashSymbolicateResponse?
    @State private var problem: String?
    var body: some View {
        List {
            Section(report.process) {
                Button("读取原始报告") { Task { await open() } }
                Button("按项目 dSYM 符号化") { Task { do { symbols = try await DevelopmentAPI.send(CrashSymbolicateRequest(id: report.id, projectID: projectID)); problem = nil } catch { problem = error.localizedDescription } } }
            }
            if let symbols {
                Section("符号化结果") {
                    Text("匹配镜像 \(symbols.matchedImageUUIDs.count) 个")
                    ForEach(Array(symbols.crashedThread.enumerated()), id: \.offset) { _, frame in
                        VStack(alignment: .leading) { Text("\(frame.index)  \(frame.image)  \(frame.symbol ?? frame.address)"); if let file = frame.file { Text("\(file):\(frame.line ?? 0)").font(.caption) } }.font(.system(.caption, design: .monospaced))
                    }
                    ForEach(symbols.suspects, id: \.self) { Text("可疑镜像：" + $0) }
                }
            }
            if !source.isEmpty { Section("原始报告") { Text(source).font(.system(.caption, design: .monospaced)).textSelection(.enabled) } }
            if let problem { Text(problem).foregroundColor(.red) }
        }.navigationTitle("崩溃报告")
    }
    private func open() async {
        do {
            let reply = try await DevelopmentAPI.sendRaw(operation: "crashOpen", payload: ["id": report.id])
            source = (reply["file"] as? [String: Any])?["text"] as? String ?? "报告不是 UTF-8 文本。"; problem = nil
        } catch { problem = error.localizedDescription }
    }
}

@MainActor struct DevelopmentLoadCheckView: View {
    let buildID: String
    var projectID: String? = nil
    @State private var target = "SpringBoard"
    @State private var respring = false
    @State private var window = 30
    @State private var task: DevelopmentSavedTask?
    @State private var problem: String?
    var body: some View {
        Form {
            Section("确认实际加载") {
                TextField("目标进程或 bundle ID", text: $target).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                Toggle("监听开始后 Respring", isOn: $respring)
                Stepper("监听 \(window) 秒", value: $window, in: 1...600)
                Text("按构建标记日志确认，不读取危险的进程镜像列表。任务执行成功与插件已加载是两个不同结论。").font(.caption).foregroundColor(.secondary)
                Button("开始确认…") { Task { await check() } }.disabled(target.isEmpty)
            }
            if let problem { Text(problem).foregroundColor(.red) }
        }.navigationTitle("加载确认")
        .sheet(item: $task) { task in MinisNavigationStack { DevelopmentTaskView(task: task) } }
    }
    private func check() async {
        do {
            let handle = try await DevelopmentAPI.send(ConfirmLoadedRequest(buildID: buildID, targetID: target, projectID: projectID, trigger: respring ? .respring : nil, logWindowSeconds: Double(window)))
            task = DevelopmentTaskStore.shared.add(handle, title: "确认插件加载", projectID: projectID); problem = nil
        } catch { problem = error.localizedDescription }
    }
}
