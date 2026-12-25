// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore

/// A child PID is not proof of a registered Mach service. Only a reply
/// from the normal, authenticated transport establishes readiness.
enum NativeEngineBootstrap {
    private static let diagnosticLock = NSLock()
    private static var history = "尚未尝试启动"
    static var diagnosticSummary: String {
        diagnosticLock.lock(); defer { diagnosticLock.unlock() }
        return history
    }

    private static func record(_ message: String) {
        let line = "[EngineBootstrap] \(ISO8601DateFormatter().string(from: Date())) \(message)"
        diagnosticLock.lock()
        if history == "尚未尝试启动" {
            history = line
        } else {
            history += "\n" + line
        }
        // 只保留最近 20 行，包含路径扫描失败的记录。
        var kept = history.components(separatedBy: "\n")
        if kept.count > 20 { kept = Array(kept.suffix(20)) }
        history = kept.joined(separator: "\n")
        diagnosticLock.unlock()
        // [T-engine-diag-hush] 不写 NSLog：诊断页会连续 probe，日志走 stderr 会被
        // LoggingManager 的 writer 反复 tee，2026-12-24 的崩溃就出在那条线程的
        // Data.reserveCapacity（堆已损坏）。诊断内容照样落盘与显示。

        // 写进 App 自己的容器：jbroot 下的 Documents 未必对当前进程可见。
        if let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            let url = library.appendingPathComponent("Logs/NativeEngineBootstrap.log")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                do {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data((line + "\n").utf8))
                } catch { }
            }
        }
    }

    /// A transport failure is recovered only through launchd's privileged Mach
    /// service. The app must never spawn the root daemon itself: posix_spawn
    /// inherits the app's uid (501), and apelind correctly exits in that case.
    @MainActor static func recoverHello() async throws -> [String: Any] {
        try Task.checkCancellation()
        record("传输断开；通过特权 XPC Mach service 请求 launchd 恢复 daemon（不从 App 直接 spawn）")
        do {
            let reply = try await DevelopmentAPI.sendRawOnce(operation: "hello", payload: [:], inputURL: nil)
            record("launchd 恢复后 hello 成功")
            return reply
        } catch {
            if !Task.isCancelled { record("launchd 恢复后 hello 失败：\(error.localizedDescription)") }
            throw error
        }
    }


    /// 候选顺序：app bundle 内 → 每个 .jbroot-* → 真实根。
    /// 返回值不做存在性过滤，诊断里要能看到"查过哪些位置"。
    static func daemonCandidates() -> [String] {
        let suffix = "/usr/libexec/zengniu-minis-devkitd"
        var candidates: [String] = [Bundle.main.bundlePath + suffix]
        let fm = FileManager.default
        for root in ["/var/containers/Bundle/Application", "/private/var/containers/Bundle/Application",
                     "/var/mobile/Containers/Bundle/Application"] {
            let base = URL(fileURLWithPath: root, isDirectory: true)
            let entries = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
            for entry in entries where entry.lastPathComponent.hasPrefix(".jbroot-") {
                candidates.append(entry.path + suffix)
            }
        }
        candidates.append(suffix)
        // rootless（/var/jb）与 roothide 之外的历史布局，一并探测，诊断里能看到查过哪些位置。
        candidates.append("/var/jb" + suffix)
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    /// 兼容旧调用：返回第一个可执行候选。
    static func locateDaemon() -> String? {
        daemonCandidates().first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Kept for reading logs written by older builds; new builds never spawn the daemon.
    static func spawnLogURL() -> URL {
        URL(fileURLWithPath: RoothideRoot.mobileHome(for: Bundle.main.bundlePath)
            + "/Documents/com.zengniu.minis.devkit/spawn.out")
    }
}
