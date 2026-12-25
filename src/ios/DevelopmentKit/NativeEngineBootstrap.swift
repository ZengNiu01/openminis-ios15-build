// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore

/// A child PID is not proof of a registered Mach service. Only a reply
/// from the normal, authenticated transport establishes readiness.
enum NativeEngineBootstrap {
    private static let spawnLock = NSLock()
    private static let diagnosticLock = NSLock()
    private static var lastSpawnAt = Date.distantPast
    private static let respawnCooldown: TimeInterval = 6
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

    /// Called only after a transport failure. DaemonClient already retries
    /// hello for ten seconds per round. Never nest another preflight or loop.
    @MainActor static func recoverHello() async throws -> [String: Any] {
        try await startForRecovery()
        try Task.checkCancellation()
        do {
            let reply = try await DevelopmentAPI.sendRawOnce(operation: "hello", payload: [:], inputURL: nil)
            record("恢复后 hello 成功")
            return reply
        } catch {
            if !Task.isCancelled { record("恢复后 hello 失败：\(error.localizedDescription)") }
            throw error
        }
    }

    private static func startForRecovery() async throws {
        try Task.checkCancellation()
        record("首次连接失败，尝试恢复一次")
        try Task.checkCancellation()
        _ = spawnIfNeeded()
    }

    /// 只在冷却期外启动一次，避免并发调用堆出多个实例。
    private static func spawnIfNeeded() -> Bool {
        spawnLock.lock()
        let now = Date()
        let elapsed = now.timeIntervalSince(lastSpawnAt)
        guard elapsed >= respawnCooldown else {
            spawnLock.unlock()
            record("冷却期内不重复启动，只复查连接")
            return false
        }
        lastSpawnAt = now
        spawnLock.unlock()

        let searched = daemonCandidates()
        guard let path = searched.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            record("未找到可执行的 daemon。已检查：\n" + searched.joined(separator: "\n"))
            return false
        }
        guard let pid = spawn(path: path) else { return false }
        record("posix_spawn \(path) -> ok pid=\(pid)")
        observeDaemon(pid: pid)
        return true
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

    private static func spawn(path: String) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }

        // 日志落在 mobile 可写的位置，方便下次用 Filza 直接看 daemon 说了什么。
        let logPath = spawnLogURL().path
        try? FileManager.default.createDirectory(
            atPath: (logPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        posix_spawn_file_actions_addopen(&actions, 1, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_addopen(&actions, 2, logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // 新会话：app 被系统结束时不连带杀掉 daemon。
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))

        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
        var envp: [UnsafeMutablePointer<CChar>?] = [strdup("DISABLE_TWEAKS=1"), nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let result = argv.withUnsafeMutableBufferPointer { args in
            envp.withUnsafeMutableBufferPointer { environment in
                posix_spawn(&pid, path, &actions, &attributes, args.baseAddress, environment.baseAddress)
            }
        }
        guard result == 0 else {
            record("posix_spawn 失败 errno=\(result) \(String(cString: strerror(result)))")
            return nil
        }
        record("daemon 已启动 pid=\(pid)")
        return pid > 0 ? pid : nil
    }

    /// daemon 的 stdout/stderr 落盘位置（spawn 时由 file_actions 打开）。
    static func spawnLogURL() -> URL {
        URL(fileURLWithPath: RoothideRoot.mobileHome(for: Bundle.main.bundlePath)
            + "/Documents/com.zengniu.minis.devkit/spawn.out")
    }

    /// Observe only process state here, never infer the result of hello.
    private static func observeDaemon(pid: pid_t) {
        Task.detached {
            for (delay, label) in [(0.6, "0.6s"), (1.0, "1.6s")] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                var status: Int32 = 0
                let reaped = waitpid(pid, &status, WNOHANG)
                if reaped == pid {
                    let signal = status & 0x7f
                    let code = (status >> 8) & 0xff
                    record("daemon pid=\(pid) 退出（\(label)）signal=\(signal) exit=\(code)")
                    recordSpawnLogTail(pid: pid)
                    return
                }
                if kill(pid, 0) != 0 {
                    record("daemon pid=\(pid) 状态查询失败（\(label)）errno=\(errno)")
                    recordSpawnLogTail(pid: pid)
                    return
                }
                if label == "1.6s" {
                    record("daemon pid=\(pid) 仍在运行（1.6s），连接结果以 hello 为准")
                    recordSpawnLogTail(pid: pid)
                }
            }
        }
    }

    /// daemon 自己写的最后几行（NSLog 走 stderr，已被重定向到这里）。
    private static func recordSpawnLogTail(pid: pid_t) {
        let path = spawnLogURL().path
        guard let handle = FileHandle(forReadingAtPath: path) else {
            record("读不到 daemon 输出：\(path)")
            return
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 4096 ? size - 4096 : 0)
        let data = (try? handle.read(upToCount: 4096)) ?? Data()
        let lines = String(decoding: data, as: UTF8.self)
            .components(separatedBy: "\n")
            .filter { $0.contains("[\(pid):") && $0.contains("apelind:") }
        let tail = lines.suffix(8).joined(separator: "\n")
        record("daemon pid=\(pid) 输出末尾：\n\(tail.isEmpty ? "（空）" : tail)")
    }
}