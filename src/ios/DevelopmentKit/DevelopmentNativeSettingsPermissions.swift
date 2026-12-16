// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinProtocol
import LocalAuthentication

@MainActor struct DevelopmentNativeSettingsPermissionsView: View {
    // Identical preference keys and defaults to the original native settings.
    @AppStorage("agent.permissionMode") private var modeRaw = ApprovalMode.relaxed.rawValue
    @AppStorage("agent.asksBeforeScreen") private var asksBeforeScreen = true
    @State private var pending: ApprovalMode?
    @State private var expected: ApprovalMode?
    @State private var confirmation = false
    @State private var authenticating = false
    @State private var visible = false
    @State private var authentication: LAContext?
    @State private var message: String?
    @Environment(\.scenePhase) private var scenePhase
    private var mode: ApprovalMode { ApprovalMode(rawValue: modeRaw) ?? .relaxed }

    var body: some View {
        Form {
            Section {
                ForEach([ApprovalMode.confirm, .relaxed, .full], id: \.rawValue) { value in
                    Button { select(value) } label: {
                        HStack {
                            Text(title(value))
                            Spacer()
                            if value == mode { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                    }
                    .accessibilityValue(value == mode ? "已选中" : "未选中")
                    .disabled(authenticating)
                }
            } header: { Text("原生代理权限") } footer: {
                Text("严格模式下，原生脚本逐次确认；宽松模式允许普通脚本，root命令仍须逐次精确确认并验证设备所有者。完全模式使用启用时的所有者验证，不再逐条确认root命令。普通开发与构建遵循原生项目和摘要校验；安装／卸载及重启桌面在严格／宽松模式下按明确指令或会话授权确认。")
            }
            Section {
                Toggle("使用屏幕前询问", isOn: $asksBeforeScreen)
                Button("撤销全部会话的免确认授权") {
                    DevelopmentApprovalGate.shared.revokeAllSessions()
                    message = "会话免确认授权已撤销。"
                }
            } footer: {
                Text("开启屏幕询问后，截图、读取界面、界面操作和可识别的屏幕命令在任何模式下都逐次确认。可发送 /原生确认 全部确认 或 /原生确认 本会话免确认；会话授权不跳过屏幕询问或root单次授权。支持“安装”“构建后安装”“安装后注销”，卸载须明确包ID或唯一准确名称，例如“卸载 com.example.tweak”。")
            }
            if authenticating { ProgressView("正在验证设备所有者…") }
            if let message { Section("结果") { Text(message) } }
        }
        .navigationTitle("权限模式")
        .onAppear { visible = true }
        .onDisappear { visible = false; authentication?.invalidate(); authentication = nil; pending = nil; confirmation = false }
        .onChange(of: scenePhase) { phase in
            if phase == .background { authentication?.invalidate(); pending = nil; confirmation = false }
        }
        .confirmationDialog(pending == .full ? "启用完全模式？" : "启用宽松模式？", isPresented: $confirmation, titleVisibility: .visible) {
            Button(pending == .full ? "验证设备所有者并启用" : "启用宽松模式", role: .destructive) {
                Task { await confirm() }
            }
            Button("取消", role: .cancel) { pending = nil }
        } message: {
            Text(pending == .full ? "保存完全模式偏好。原生引擎调用不额外弹确认，实际操作仍使用原生服务的验证。" : "代理可在应用权限内执行命令及修改，无需逐次询问。")
        }
    }

    private func title(_ value: ApprovalMode) -> String {
        switch value {
        case .confirm: return "严格"
        case .relaxed: return "宽松"
        case .full: return "完全"
        }
    }

    private func select(_ value: ApprovalMode) {
        guard !authenticating, value != mode else { return }
        message = nil
        if value == .full || (value == .relaxed && mode == .confirm) {
            expected = mode; pending = value; confirmation = true
        } else { modeRaw = value.rawValue }
    }

    private func confirm() async {
        guard let value = pending, let expected, mode == expected, visible, scenePhase == .active else {
            pending = nil; message = "权限已变化或页面不在前台，请重新选择。"; return
        }
        pending = nil
        if value == .full {
            authenticating = true
            let context = LAContext()
            authentication = context
            defer { authenticating = false; authentication = nil; context.invalidate() }
            do {
                let accepted = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                    localizedReason: "确认保存原生代理完全模式偏好。")
                guard accepted, visible, scenePhase == .active, mode == expected else {
                    message = "未启用完全模式，请重新选择并验证。"; return
                }
                modeRaw = value.rawValue
            } catch { message = "设备所有者验证未完成，权限未更改。" }
        } else { modeRaw = value.rawValue }
    }
}
