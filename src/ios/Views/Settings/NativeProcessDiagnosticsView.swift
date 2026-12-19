import SwiftUI

/// Reads apelind's self-description.
///
/// The daemon cannot be inspected from outside — `task_for_pid` returns
/// KERN_PROTECTION_FAILURE, `proc_pid_rusage` has no per-tag data — so it writes
/// `diagnostics/vm-summary.json` into its data root at startup and this page
/// renders it. No new operation is involved: the app just reads a file.
struct NativeProcessDiagnosticsView: View {
    @State private var rows: [(name: String, value: String)] = []
    @State private var note: String = "读取中…"

    /// apelind writes under mobile's home, which on roothide lives inside the
    /// randomised jbroot. Probe the plain path first, then every jbroot, and use
    /// whichever exists — the app cannot compute that hash itself.
    private static var summaryURL: URL {
        let tail = "var/mobile/Documents/com.zengniu.minis.devkit/diagnostics/vm-summary.json"
        var candidates = ["/" + tail]
        let root = "/var/containers/Bundle/Application"
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: root) {
            for name in entries.sorted() where name.hasPrefix(".jbroot-") {
                candidates.append(root + "/" + name + "/" + tail)
            }
        }
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return URL(fileURLWithPath: candidates[0])
    }

    var body: some View {
        List {
            Section {
                if rows.isEmpty {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(rows, id: \.name) { row in
                        HStack(spacing: 12) {
                            Text(row.name).font(.subheadline)
                            Spacer(minLength: 8)
                            Text(row.value).font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("apelind 自身报告")
            } footer: {
                Text("虚拟大小不等于实际占用：IOKIT 等映射即使很大，脏页少了也可回收。要看真实压力盯 physFootprint 与 resident。")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .navigationTitle("原生进程诊断")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { load() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("重新读取")
            }
        }
        .task { load() }
    }

    private func load() {
        let url = Self.summaryURL
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            rows = []
            note = "还没有数据。apelind 在下次启动时写入：\n\(url.path)"
            return
        }
        var out: [(String, String)] = []
        if let pid = object["pid"] as? Int { out.append(("进程号", "\(pid)")) }
        if let at = object["generatedAt"] as? String { out.append(("生成时间", at)) }
        func mb(_ key: String, _ label: String) {
            if let value = object[key] as? Double { out.append((label, String(format: "%.1f MB", value))) }
        }
        mb("physFootprintMB", "物理足迹")
        mb("residentMB", "常驻 (resident)")
        mb("compressedMB", "其中被压缩")
        mb("internalMB", "internal")
        mb("externalMB", "external")
        mb("wiredMB", "wired")
        if let error = object["taskInfoError"] as? Int { out.append(("task_info 错误", "\(error)")) }
        if let tags = object["tags"] as? [[String: Any]] {
            for tag in tags.prefix(12) {
                guard let name = tag["name"] as? String,
                      let value = tag["vsizeMB"] as? Double else { continue }
                out.append((name, String(format: "%.1f MB", value)))
            }
        }
        rows = out
        if out.isEmpty { note = "文件存在，但没有可解析的字段。" }
    }
}