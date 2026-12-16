// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinProtocol

@MainActor struct DevelopmentNativeSettingsPasscodeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: DevicePasscodeState?
    @State private var passcode = ""
    @State private var busy = false
    @State private var testing = false
    @State private var needsRefresh = false
    @State private var confirmTest = false
    @State private var confirmRemove = false
    @State private var message: String?

    var body: some View {
        Form {
            Section("原生状态") {
                Text(stateTitle)
                Button("刷新状态") { Task { await refresh() } }.disabled(busy)
            }
            Section {
                SecureField("此设备的锁屏密码", text: $passcode)
                    .textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                    .disabled(busy)
                Button("测试并保存…") { confirmTest = true }
                    .disabled(busy || state?.device != .passcode || DevicePasscode.problem(passcode) != nil)
                if !passcode.isEmpty, let problem = DevicePasscode.problem(passcode) {
                    Text(problem).font(.caption).foregroundColor(.secondary)
                }
            } header: { Text("锁屏密码") } footer: {
                Text("测试会真实锁定设备，并尝试一次密码解锁。只有测试通过才会保存到原生安全存储；失败后请先手动解锁，不会自动重试。密码不写入项目、偏好设置或页面日志。")
            }
            Section {
                Button("移除已保存的密码…", role: .destructive) { confirmRemove = true }
                    .disabled(busy || state?.saved != true)
            }
            if busy { ProgressView(testing ? "正在锁定并测试解锁…" : "正在读取原生结果…") }
            if let message { Section("结果") { Text(message) } }
        }
        .navigationTitle("设备密码")
        .task { await refresh() }
        .onDisappear { passcode = ""; confirmTest = false }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                if busy { needsRefresh = true } else { Task { await refresh() } }
            } else if !testing {
                passcode = ""; confirmTest = false
            }
        }
        .confirmationDialog("锁定设备并测试密码？", isPresented: $confirmTest, titleVisibility: .visible) {
            Button("锁定、测试并保存", role: .destructive) { Task { await testAndSave() } }
            Button("取消", role: .cancel) { passcode = "" }
        } message: {
            Text("设备将真实锁屏，原生服务只尝试解锁一次。有失败次数或延迟时会拒绝尝试。请确认这是当前设备的正确密码，并准备好手动解锁。")
        }
        .confirmationDialog("移除原生保存的设备密码？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("移除", role: .destructive) { Task { await remove() } }
        } message: { Text("之后自动化测试无法使用该密码解锁设备，直到重新测试并保存。") }
    }

    private var stateTitle: String {
        guard let state else { return "尚未读取状态" }
        switch state.device {
        case .passcode: return state.saved ? "已保存且通过解锁测试" : "尚未保存通过测试的密码"
        case .noPasscode: return "设备没有锁屏密码，无需保存"
        case .icliOutdated: return "设备工具版本过旧，无法测试密码"
        case .unknown: return "设备工具不可用或状态无法读取"
        }
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { state = try await DevelopmentAPI.send(DevicePasscodeStateRequest()) }
        catch { state = nil; message = "无法读取原生状态，请显式刷新后再试。" }
    }

    private func testAndSave() async {
        guard !busy, scenePhase == .active, state?.device == .passcode,
              DevicePasscode.problem(passcode) == nil else { passcode = ""; return }
        let request = DevicePasscodeSaveRequest(passcode: passcode)
        passcode = ""
        busy = true; testing = true; message = nil
        do {
            let response = try await DevelopmentAPI.send(request)
            state = response.state
            message = outcomeTitle(response.outcome)
            if let attempts = response.failedAttempts { message! += " 设备报告失败次数：\(attempts)。" }
        } catch {
            // Never render arbitrary errors or response detail for a secret-bearing call.
            // A lost reply is not evidence that the test failed; do not resubmit.
            state = nil
            message = "未取得测试结果；不会重试。请手动解锁并刷新原生状态，以确认是否已经保存。"
            needsRefresh = true
        }
        busy = false; testing = false
        if needsRefresh, scenePhase == .active { needsRefresh = false; await refresh() }
    }

    private func remove() async {
        guard !busy else { return }
        busy = true; passcode = ""
        do {
            _ = try await DevelopmentAPI.send(DevicePasscodeRemoveRequest())
            state = nil; message = "移除请求已完成。"
        } catch { message = "移除请求未取得结果，请刷新状态确认。" }
        busy = false
        await refresh()
    }

    private func outcomeTitle(_ outcome: DevicePasscodeTestOutcome) -> String {
        switch outcome {
        case .saved: return "密码已通过真实解锁测试并保存。"
        case .noPasscode: return "设备没有密码，没有保存或尝试。"
        case .rejected: return "密码被拒绝，未保存；请先手动解锁。"
        case .refused: return "已有失败次数或设备正在延迟输入，没有尝试；请先手动解锁。"
        case .didNotLock: return "设备未及时进入需要密码的锁定状态，没有尝试。"
        case .icliOutdated: return "设备工具版本过旧，没有尝试。"
        case .failed: return "测试未正常完成，未保存；请先手动解锁。"
        }
    }
}
