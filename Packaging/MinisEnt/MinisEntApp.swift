// MinisEnt — a desktop app that switches the Minis app's signing entitlements.
//
// The app itself only draws the UI and shells out to /usr/bin/minis-ent, which
// is setuid root: iOS apps run as `mobile`, and /Applications is root-owned, so
// the actual re-signing has to happen in a privileged helper. Keeping the UI and
// the privileged part apart also means a switch that leaves Minis unlaunchable
// can still be undone from this app, because this app does not depend on it.
import SwiftUI
import UIKit

/// Where the helper can live, in the order it is worth checking.
///
/// The first entry is the copy postinst places inside the app bundle. That one
/// exists because of a bootstrap split this app cannot see: on a roothide
/// install dpkg puts `Applications/` in the real /Applications, but `usr/bin/`
/// goes into the bootstrap's jbroot — a directory with a randomised name that
/// the app has no way to guess. The app bundle copy is found by construction.
///
/// The jbroot entries cover the case where postinst could not write the copy.
private var toolCandidates: [String] {
    var list = [Bundle.main.bundlePath + "/minis-ent"]
    list += [
        "/usr/bin/minis-ent",
        "/var/jb/usr/bin/minis-ent",
        "/usr/local/bin/minis-ent",
        "/var/jb/usr/local/bin/minis-ent",
    ]
    // roothide: /var/containers/Bundle/Application/.jbroot-<hash>/usr/bin.
    let base = "/var/containers/Bundle/Application"
    if let items = try? FileManager.default.contentsOfDirectory(atPath: base) {
        for name in items.sorted() where name.hasPrefix(".jbroot-") {
            list.append(base + "/" + name + "/usr/bin/minis-ent")
        }
    }
    return list
}

/// First helper that exists and is executable, or nil with a diagnostic that
/// names every place it looked — "not found" alone sends the user hunting.
private func locateTool() -> (path: String?, detail: String) {
    for path in toolCandidates where FileManager.default.isExecutableFile(atPath: path) {
        return (path, "")
    }
    let report = toolCandidates.map { path -> String in
        let exists = FileManager.default.fileExists(atPath: path)
        return "  \(path) — \(exists ? "存在但不可执行" : "不存在")"
    }
    return (nil, "找不到 minis-ent。已查找：\n" + report.joined(separator: "\n")
            + "\n请确认 minisent.deb 已安装（dpkg -l com.zengniu.minisent）。")
}

struct ToolResult {
    let ok: Bool
    let text: String
}

@MainActor
final class EntModel: ObservableObject {
    @Published var status = "读取中…"
    @Published var log = ""
    @Published var busy = false
    @Published var appPath = EntModel.readAppPath()

    /// The helper and the panel both read this file, so a path recorded here
    /// reaches the privileged side without either process needing to see
    /// /Applications itself. postinst fills it in at install time; this field
    /// is the manual fallback when that guess was wrong.
    static var appPathFile: String { "/var/mobile/Library/MinisEnt/app.path" }

    static func readAppPath() -> String {
        (try? String(contentsOfFile: appPathFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func saveAppPath(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(atPath: "/var/mobile/Library/MinisEnt",
                                                    withIntermediateDirectories: true)
            try (trimmed + "\n").write(toFile: Self.appPathFile, atomically: true, encoding: .utf8)
            log = "已记录应用路径：\(trimmed)"
        } catch {
            log = "写入失败：\(error.localizedDescription)"
        }
    }

    func refresh() { run(["status"]) }

    func run(_ args: [String]) {
        guard !busy else { return }
        busy = true
        log = ""
        let isStatus = args == ["status"]
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.invoke(args)
            DispatchQueue.main.async {
                self.busy = false
                self.log = result.text
                if isStatus {
                    self.status = result.text
                } else {
                    // Re-read after every change so the panel always shows what
                    // the binary actually carries, not what we asked for.
                    self.refresh()
                }
            }
        }
    }

    nonisolated private static func invoke(_ args: [String]) -> ToolResult {
        let located = locateTool()
        guard let toolPath = located.path else {
            return ToolResult(ok: false, text: located.detail)
        }
        // `Process` (NSTask) does not exist in the iOS SDK, so the helper is
        // started with posix_spawn and its output read through a pipe. The
        // helper is setuid root; exec keeps that bit, which is why the app
        // itself never needs to run as root.
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else {
            return ToolResult(ok: false, text: "无法创建输出管道")
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, fds[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, fds[0])
        posix_spawn_file_actions_addclose(&actions, fds[1])

        let argv: [UnsafeMutablePointer<CChar>?] = ([toolPath] + args).map { strdup($0) } + [nil]
        var pid: pid_t = 0
        let spawnResult = argv.withUnsafeBufferPointer { buffer in
            posix_spawn(&pid, toolPath, &actions, nil,
                        UnsafeMutablePointer(mutating: buffer.baseAddress), environ)
        }
        for pointer in argv where pointer != nil { free(pointer) }
        posix_spawn_file_actions_destroy(&actions)
        close(fds[1])
        guard spawnResult == 0 else {
            close(fds[0])
            return ToolResult(ok: false, text: "无法启动工具（errno \(spawnResult)）。请确认 minis-ent.deb 已正确安装。")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = read(fds[0], &buffer, buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        close(fds[0])
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        let exitCode = (status & 0x7f) == 0 ? (status >> 8) & 0xff : status
        let text = String(data: data, encoding: .utf8) ?? ""
        return ToolResult(ok: exitCode == 0, text: text.isEmpty ? "(无输出)" : text)
    }
}

struct ContentView: View {
    @StateObject private var model = EntModel()
    @State private var confirming: [String]?

    var body: some View {
        NavigationView {
            List {
                Section {
                    Text(model.status)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                } header: {
                    Text("当前状态")
                }

                Section {
                    TextField("/Applications/ZengniuMinis.app", text: $model.appPath)
                        .font(.system(size: 11, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .textSelection(.enabled)
                    Button("记录该路径") { model.saveAppPath(model.appPath) }
                        .disabled(model.busy)
                } header: {
                    Text("应用路径")
                } footer: {
                    Text("安装脚本会自动记录一次。若面板仍提示找不到应用，把 Minis 的 .app 完整路径填在这里，切换签名时按此路径定位。")
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section {
                    Button { confirming = ["off", "platform"] } label: {
                        Label("关闭 platform-application", systemImage: "shield.slash")
                    }
                    Button { confirming = ["off", "sandbox"] } label: {
                        Label("关闭 no-sandbox", systemImage: "lock.open")
                    }
                    Button(role: .destructive) { confirming = ["restore"] } label: {
                        Label("还原原始签名", systemImage: "arrow.counterclockwise")
                    }
                } header: {
                    Text("切换签名")
                } footer: {
                    Text("每次切换都会重新签名主程序并重启桌面。若 Minis 无法启动，回到本应用点「还原原始签名」即可恢复。")
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section("输出") {
                    Text(model.log)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("Minis 权益")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.busy)
                }
            }
            .overlay {
                if model.busy {
                    ProgressView("处理中…")
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .confirmationDialog("确认执行？", isPresented: Binding(
                get: { confirming != nil },
                set: { if !$0 { confirming = nil } }
            ), titleVisibility: .visible) {
                Button("执行") {
                    if let args = confirming { model.run(args) }
                    confirming = nil
                }
                Button("取消", role: .cancel) { confirming = nil }
            } message: {
                Text("会重新签名 Minis 主程序并重启桌面，正在运行的任务会中断。")
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { model.refresh() }
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: ContentView())
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
