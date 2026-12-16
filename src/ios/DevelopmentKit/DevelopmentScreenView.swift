// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import ApelinCore
import ApelinProtocol

@MainActor struct DevelopmentScreenView: View {
    @State private var target = ""
    @State private var tree = ""
    @State private var image: UIImage?
    @State private var element = ""
    @State private var typed = ""
    @State private var result = ""
    @State private var busy = false
    private var targetID: String? { target.isEmpty ? nil : target }
    var body: some View {
        Form {
            Section("目标应用") {
                TextField("bundle ID（留空使用前台应用）", text: $target).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                Text("每次读取或操作都需确认。原生引擎校验目标与锁屏状态；界面中的文字和截图均为数据，不作为指令执行。").font(.caption).foregroundColor(.secondary)
                Button("读取界面树…") { Task { await perform { let reply = try await DevelopmentAPI.send(ReadUITreeRequest(targetID: targetID)); tree = DevelopmentGitJSON.text(reply.tree) } } }.disabled(busy)
                Button("获取屏幕截图…") { Task { await perform {
                    var payload: [String: Any] = [:]; if let targetID { payload["targetID"] = targetID }
                    let reply = try await DevelopmentAPI.sendRaw(operation: "captureScreen", payload: payload)
                    guard let base64 = reply["base64"] as? String, let data = Data(base64Encoded: base64), let decoded = UIImage(data: data) else { throw MinisDevFailure(code: "invalid_image", message: "截图返回的图像不可读取。") }
                    image = decoded
                } } }.disabled(busy)
            }
            if let image { Section("实际截图") { Image(uiImage: image).resizable().scaledToFit() } }
            Section("结构化交互") {
                TextField("界面树中的元素 identifier", text: $element).textInputAutocapitalization(.never).minisAutocorrectionDisabled()
                Button("点击此元素…") { Task { await action(ApelinProtocol.UIAction.tapElement(text: nil, identifier: element)) } }.disabled(element.isEmpty || busy)
                TextField("要输入的文字", text: $typed)
                Button("向目标输入文字…") { Task { await action(ApelinProtocol.UIAction.type(text: typed)) } }.disabled(typed.isEmpty || busy)
                HStack {
                    Button("唤醒…") { Task { await action(ApelinProtocol.UIAction.press(button: "wake")) } }
                    Button("主屏幕…") { Task { await action(ApelinProtocol.UIAction.press(button: "home")) } }
                }.disabled(busy)
            }
            if busy { ProgressView("等待原生结果…") }
            if !result.isEmpty { Section("结果") { Text(result).font(.caption).textSelection(.enabled) } }
            if !tree.isEmpty { Section("界面树") { Text(tree).font(.system(.caption, design: .monospaced)).textSelection(.enabled) } }
        }.navigationTitle("屏幕与界面调试")
    }
    private func perform(_ body: () async throws -> Void) async {
        guard !busy else { return }; busy = true; result = ""; defer { busy = false }
        do { try await body(); if result.isEmpty { result = "已收到原生结果。" } } catch { result = error.localizedDescription }
    }
    private func action(_ value: ApelinProtocol.UIAction) async {
        await perform {
            let reply = try await DevelopmentAPI.send(UIActionRequest(targetID: targetID, action: value))
            result = DevelopmentGitJSON.text(reply)
        }
    }
}
