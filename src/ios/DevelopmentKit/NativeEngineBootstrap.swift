// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore

/// [T-devkit-spawn] TrollStore 版 Minis 与 deb 装的 daemon 不在同一个 bootstrap 域。
///
/// 实测事实（1.15.58-3 安装日志）：launchd 把 daemon 拉起在 `user/501`，端点
/// `com.zengniu.minis.devkit.service` 确实注册成功；而 TrollStore 版 app 是 UI
/// 进程，跑在 `gui/501`。两个域同名但端口表不互通，所以 app 一 lookup 就是
/// `backendUnavailable`。
///
/// 这里让 app 自己 posix_spawn 一份 daemon：子进程继承 app 的 bootstrap 域，
/// 服务就落在 app 能看见的地方。`POSIX_SPAWN_SETSID` 让它脱离 app 的生命周期，
/// app 退出后仍然存活。
enum NativeEngineBootstrap {
    private static let spawnLock = NSLock()
    private static let diagnosticLock = NSLock()
    private static var lastSpawnAt = Date.distantPast
    private static let respawnCooldown: TimeInterval = 6
    private(set) static var diagnosticSummary = "尚未尝试启动"

    private static func record(_ message: String) {
        let line = "[EngineBootstrap] \(ISO8601DateFormatter().string(from: Date())) \(message)"
        diagnosticLock.lock()
        if diagnosticSummary == "尚未尝试启动" {
            diagnosticSummary = line
        } else {
            diagnosticSummary += "\n" + line
        }
        // 只保留最近 12 行，包含路径扫描失败的记录。
        var kept = diagnosticSummary.components(separatedBy: "\n")
        if kept.count > 12 { kept = Array(kept.suffix(12)) }
        diagnosticSummary = kept.joined(separator: "\n")
        diagnosticLock.unlock()
        NSLog("%@", line)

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

    /// 确保 daemon 在跑；能 `hello` 就算成功。返回是否可用。
    static func ensureRunning() async -> Bool {
        if await probe() { return true }
        guard spawnIfNeeded() else {
            // 刚 spawn 过，直接等它注册完
            return await waitForService()
        }
        return await waitForService()
    }

    /// 一次 `hello`。用 `sendRawOnce` 避开 sendRaw 的自动恢复，避免递归。
    private static func probe() async -> Bool {
        (try? await DevelopmentAPI.sendRawOnce(operation: "hello", payload: [:], inputURL: nil)) != nil
    }

    private static func waitForService() async -> Bool {
        for _ in 0 ..< 12 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if await probe() { return true }
        }
        return false
    }

    /// 只在冷却期外启动一次，避免并发调用堆出多个实例。
    static func spawnIfNeeded() -> Bool {
        spawnLock.lock()
        let now = Date()
        let elapsed = now.timeIntervalSince(lastSpawnAt)
        guard elapsed >= respawnCooldown else {
            spawnLock.unlock()
            return false
        }
        lastSpawnAt = now
        spawnLock.unlock()

        let searched = daemonCandidates()
        guard let path = searched.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            record("未找到可执行的 daemon。已检查：\n" + searched.joined(separator: "\n"))
            return false
        }
        let ok = spawn(path: path)
        record("posix_spawn \(path) -> \(ok ? "ok" : "failed")")
        return ok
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
        candidates.append("/var/jb/usr/libexec/zengniu-minis-devkitd")
        return candidates
    }

    /// 兼容旧调用：返回第一个可执行候选。
    static func locateDaemon() -> String? {
        daemonCandidates().first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func spawn(path: String) -> Bool {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }

        // 日志落在 mobile 可写的位置，方便下次用 Filza 直接看 daemon 说了什么。
        let logPath = RoothideRoot.mobileHome(for: Bundle.main.bundlePath)
            + "/Documents/com.zengniu.minis.devkit/spawn.out"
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
            return false
        }
        record("daemon 已启动 pid=\(pid)")
        return pid > 0
    }
}