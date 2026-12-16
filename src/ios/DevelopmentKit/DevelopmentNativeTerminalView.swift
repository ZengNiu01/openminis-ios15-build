// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentNativeTerminalView: View {
    var projectID: String? = nil
    @State private var opened: PtyOpenResponse?
    @State private var busy = false
    @State private var problem: String?
    @State private var columns = 80
    @State private var rows = 24
    var body: some View {
        Group {
            if let opened { DevelopmentTerminalSessionView(opened: opened, onClosed: { self.opened = nil }) }
            else {
                Form {
                    Section("iOS 原生终端") {
                        Text("在 Apelin 原生环境中启动 mobile 用户 shell，不是 Alpine 终端；工作目录绑定当前项目。")
                        Stepper("列数 \(columns)", value: $columns, in: 20...300)
                        Stepper("行数 \(rows)", value: $rows, in: 10...100)
                        Button("打开原生终端…") { Task { await open() } }.disabled(busy)
                        if busy { ProgressView("连接原生终端…") }
                    }
                    if let problem { Section("连接结果") { Text(problem).foregroundColor(.red).textSelection(.enabled) } }
                }
            }
        }.navigationTitle("原生终端")
    }
    private func open() async {
        busy = true; defer { busy = false }
        do {
            let response = try await DevelopmentAPI.send(PtyOpenRequest(columns: columns, rows: rows, projectID: projectID))
            _ = try await DevelopmentAPI.send(PtyAttachRequest(taskID: response.task.taskID, afterSeq: .start, waitMilliseconds: 0, wantsDescriptor: true))
            opened = response; problem = nil
        } catch { problem = error.localizedDescription }
    }
}

@MainActor private struct DevelopmentTerminalSessionView: View {
    let opened: PtyOpenResponse
    let onClosed: () -> Void
    @StateObject private var model: DevelopmentTaskModel
    @State private var input = ""
    @State private var writing = false
    @State private var retry = 0
    @State private var closeConfirm = false
    init(opened: PtyOpenResponse, onClosed: @escaping () -> Void) {
        self.opened = opened; self.onClosed = onClosed
        _model = StateObject(wrappedValue: DevelopmentTaskModel(opened.task))
    }
    var body: some View {
        VStack {
            HStack { Text(model.state.rawValue).font(.caption); Spacer(); Button("关闭会话…", role: .destructive) { closeConfirm = true } }.padding(.horizontal)
            ScrollView {
                Text(model.lines.joined(separator: "\n")).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.background(Color(.secondarySystemBackground))
            if let problem = model.problem { Text(problem).font(.caption).foregroundColor(.red); Button("恢复读取") { retry += 1 } }
            HStack {
                TextField("输入命令或交互响应", text: $input).font(.system(.body, design: .monospaced)).textInputAutocapitalization(.never).minisAutocorrectionDisabled().onSubmit { sendLine() }
                Button("发送") { sendLine() }.disabled(writing || model.finished)
            }.padding(.horizontal)
            HStack { Button("Tab") { send("\t") }; Button("Ctrl-C") { send("\u{03}") }; Button("Ctrl-D") { send("\u{04}") }; Button("↑") { send("\u{1b}[A") }; Button("↓") { send("\u{1b}[B") } }.buttonStyle(.bordered).disabled(writing || model.finished)
        }
        .task(id: retry) { await model.follow() }
        .confirmationDialog("关闭原生 shell？", isPresented: $closeConfirm) {
            Button("关闭会话", role: .destructive) { Task { do { _ = try await DevelopmentAPI.send(PtyCloseRequest(sessionID: opened.sessionID)); onClosed() } catch { model.problem = error.localizedDescription } } }
        }
    }
    private func sendLine() { let text = input; input = ""; send(text + "\n") }
    private func send(_ text: String) {
        guard !writing, !model.finished else { return }; writing = true
        Task { defer { writing = false }; do { _ = try await DevelopmentAPI.sendRaw(operation: "terminalInput", payload: ["taskID": opened.task.taskID.rawValue, "text": text]) } catch { model.problem = error.localizedDescription } }
    }
}
