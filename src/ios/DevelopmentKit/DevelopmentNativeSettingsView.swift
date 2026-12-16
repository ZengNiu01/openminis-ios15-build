// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Embed in the existing development MinisNavigationStack. No separate settings store.
@MainActor struct DevelopmentNativeSettingsView: View {
    var body: some View {
        Form {
            Section("原生代理设置") {
                NavigationLink("设备密码") { DevelopmentNativeSettingsPasscodeView() }
                NavigationLink("权限模式") { DevelopmentNativeSettingsPermissionsView() }
                NavigationLink("公共自定义指令") { DevelopmentNativeSettingsInstructionsView() }
            }
            Section {
                Text("模型配置、记忆和技能请使用 Minis 已有设置。此页只补充原生开发功能的设置缺项。")
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
        .navigationTitle("原生设置")
    }
}
