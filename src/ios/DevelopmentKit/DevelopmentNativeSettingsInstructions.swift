// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import ApelinCore

/// Disk locking and fsync are never performed by the main actor.
private actor DevelopmentNativeSettingsInstructionsStore {
    private let store = CustomInstructionsStore(root: DataFolder(home: RoothideRoot.mobileHome(for: Bundle.main.bundlePath)).root)
    func load(_ scope: InstructionsScope) throws -> CustomInstructionsStore.Loaded { try store.load(scope) }
    func save(_ text: String, scope: InstructionsScope, replacing previous: String) throws {
        try store.save(text, for: scope, replacing: previous)
    }
}

@MainActor struct DevelopmentNativeSettingsInstructionsView: View {
    var projectID: String? = nil
    private var scope: InstructionsScope { projectID.map { .project($0) } ?? .allChats }
    @State private var store = DevelopmentNativeSettingsInstructionsStore()
    @State private var draft = ""
    @State private var previous: String?
    @State private var busy = false
    @State private var conflicted = false
    @State private var confirmReload = false
    @State private var confirmClear = false
    @State private var message: String?
    private var normalized: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        normalized.count <= CustomInstructionsStore.maximumCharacters &&
        normalized.utf8.count < CustomInstructionsStore.maximumBytes && !normalized.utf8.contains(0)
    }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $draft).frame(minHeight: 220)
                    .accessibilityLabel("所有聊天的公共自定义指令")
                    .disabled(busy || previous == nil)
                Text("\(normalized.count) / \(CustomInstructionsStore.maximumCharacters) 字符")
                    .font(.caption).foregroundColor(valid ? .secondary : .red)
                Button("保存") { Task { await save(draft) } }
                    .disabled(busy || previous == nil || conflicted || !valid || normalized == previous)
                Button("清空已保存指令…", role: .destructive) { confirmClear = true }
                    .disabled(busy || previous == nil || conflicted || (previous == "" && draft.isEmpty))
                Button("重新读取…") {
                    if previous != nil && normalized != previous { confirmReload = true }
                    else { Task { await load() } }
                }.disabled(busy)
            } header: { Text(projectID == nil ? "所有聊天" : "当前项目") } footer: {
                Text("使用原生公共指令存储。下一条消息生效，不改变权限或审批规则。项目指令优先于公共指令；本页编辑当前所选范围。空白内容保存后将清除指令。")
            }
            if busy { ProgressView("正在访问原生指令…") }
            if let message { Section("结果") { Text(message) } }
        }
        .navigationTitle(projectID == nil ? "公共自定义指令" : "项目自定义指令")
        .task { if previous == nil { await load() } }
        .confirmationDialog("丢弃草稿并重新读取？", isPresented: $confirmReload, titleVisibility: .visible) {
            Button("丢弃草稿并重新读取", role: .destructive) { Task { await load() } }
        } message: { Text("将读取最新保存的公共指令。当前未保存的草稿会被替换。") }
        .confirmationDialog("清空公共自定义指令？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { Task { await save("") } }
        } message: { Text("保存的公共指令和本页草稿将清空。若其他窗口已经修改保存内容，本次清空会被拒绝。") }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let loaded = try await store.load(scope)
            previous = loaded.text; draft = loaded.text; conflicted = false
            message = loaded.setAside == nil ? nil : "原指令文件不可安全读取，已由公共存储保留旁置副本；本页从空白开始。"
        } catch { message = "无法读取公共指令；当前草稿已保留。请检查原生数据目录后重新读取。" }
    }

    private func save(_ text: String) async {
        guard !busy, !conflicted, let previous else { return }
        busy = true
        defer { busy = false }
        do {
            try await store.save(text, scope: scope, replacing: previous)
            // Preserve precisely the successful baseline. A new load could race
            // another writer and must never silently adopt that writer's text.
            let saved = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self.previous = saved; draft = saved
            message = saved.isEmpty ? "已清空公共指令。" : "已保存；下一条消息生效。"
        } catch CustomInstructionsError.changed {
            conflicted = true
            message = "其他窗口或进程已修改指令，保存已拒绝，草稿已保留。请先复制需要保留的内容，再重新读取并合并；不会自动覆盖。"
        } catch CustomInstructionsError.tooLong {
            message = "内容超过原生存储长度限制，草稿已保留。"
        } catch CustomInstructionsError.invalidContent {
            message = "内容含不支持的 NUL 字符，草稿已保留。"
        } catch {
            message = "保存未完成，草稿已保留。请检查原生数据目录；不会自动重试。"
        }
    }
}
