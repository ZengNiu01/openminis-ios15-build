// MinisEnt — a desktop app that switches the Minis app's signing entitlements.
//
// The app itself only draws the UI and shells out to /usr/bin/minis-ent, which
// is setuid root: iOS apps run as `mobile`, and /Applications is root-owned, so
// the actual re-signing has to happen in a privileged helper. Keeping the UI and
// the privileged part apart also means a switch that leaves Minis unlaunchable
// can still be undone from this app, because this app does not depend on it.
import SwiftUI
import UIKit

private let toolPath = "/usr/bin/minis-ent"

struct ToolResult {
    let ok: Bool
    let text: String
}

@MainActor
final class EntModel: ObservableObject {
    @Published var status = "读取中…"
    @Published var log = ""
    @Published var busy = false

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
        guard FileManager.default.isExecutableFile(atPath: toolPath) else {
            return ToolResult(ok: false, text: "找不到 \(toolPath)。\n请确认已安装 minis-ent.deb。")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: toolPath)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return ToolResult(ok: false, text: "无法启动工具：\(error.localizedDescription)")
        }
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        return ToolResult(ok: process.terminationStatus == 0,
                          text: text.isEmpty ? "(无输出)" : text)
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
