// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinCore

@_silgen_name("task_get_bootstrap_port")
func appTaskGetBootstrapPort(_ task: mach_port_t, _ port: UnsafeMutablePointer<mach_port_t>) -> Int32

@_silgen_name("bootstrap_look_up")
func appBootstrapLookUp(_ bootstrapPort: mach_port_t,
                                _ serviceName: UnsafePointer<CChar>,
                                _ servicePort: UnsafeMutablePointer<mach_port_t>) -> Int32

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
        if kept.count > 20 { kept = Array(kept.suffix(20)) }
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
    /// [T-engine-diag] 失败原因只记第一次，避免每 200ms 一条把日志刷满。
    private static var lastProbeError = ""
    private static func probe() async -> Bool {
        do {
            _ = try await DevelopmentAPI.sendRawOnce(operation: "hello", payload: [:], inputURL: nil)
            lastProbeError = ""
            return true
        } catch {
            let text = String(describing: error)
            if text != lastProbeError {
                lastProbeError = text
                record("hello 失败：\(text)")
            }
            return false
        }
    }

    private static func waitForService() async -> Bool {
        for _ in 0 ..< 12 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if await probe() { return true }
        }
        // [T-engine-diag] hello 失败时区分「服务名在本域不存在」与「存在但认证/握手失败」。
        if !lookupReported {
            lookupReported = true
            record("bootstrap lookup：\(bootstrapLookupResult())")
        }
        return false
    }

    private static var lookupReported = false

    /// 直接问 bootstrap：这个名字在当前域里注册过没有。比 hello 的错误码精确。
    static func bootstrapLookupResult() -> String {
        var bootstrapPort: mach_port_t = 0
        _ = appTaskGetBootstrapPort(mach_task_self_, &bootstrapPort)
        var servicePort: mach_port_t = 0
        let kr = AppProtocol.serviceName.withCString {
            appBootstrapLookUp(bootstrapPort, $0, &servicePort)
        }
        switch kr {
        case 0: return "找到（port \(servicePort)）"
        case 1100: return "UNKNOWN_SERVICE（本域没有这个名字）"
        case 1102: return "NOT_PRIVILEGED"
        default: return "kern_return \(kr)"
        }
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
        candidates.append("/var/jb/usr/libexec/zengniu-minis-devkitd")
        return candidates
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

    /// [T-engine-diag] spawn 只说明 exec 成功，不代表 daemon 活着、更不代表它
    /// 注册上了 Mach 服务。这里隔两拍看 pid 是否还在、退出码/信号是什么，再把
    /// daemon 自己的输出抓回来 —— 下一次诊断就能分清「没起来」「起来就退」
    /// 「活着但注册失败」这三种完全不同的故障。
    private static func observeDaemon(pid: pid_t) {
        Task.detached {
            for (delay, label) in [(0.6, "0.6s"), (1.6, "1.6s")] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                var status: Int32 = 0
                let reaped = waitpid(pid, &status, WNOHANG)
                if reaped == pid {
                    let signal = status & 0x7f
                    let code = (status >> 8) & 0xff
                    record("daemon 退出（\(label)）signal=\(signal) exit=\(code)")
                    recordSpawnLogTail()
                    return
                }
                if kill(pid, 0) != 0 {
                    record("daemon 不在（\(label)）errno=\(errno)")
                    recordSpawnLogTail()
                    return
                }
                if label == "1.6s" {
                    record("daemon 仍在运行（1.6s）但 hello 不通")
                    recordSpawnLogTail()
                }
            }
        }
    }

    /// daemon 自己写的最后几行（NSLog 走 stderr，已被重定向到这里）。
    private static func recordSpawnLogTail() {
        let path = spawnLogURL().path
        guard let handle = FileHandle(forReadingAtPath: path) else {
            record("读不到 daemon 输出：\(path)")
            return
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size > 4096 { try? handle.seek(toOffset: size - 4096) }
        let data = (try? handle.readToEnd()) ?? Data()
        let lines = String(decoding: data, as: UTF8.self)
            .components(separatedBy: "\n")
            .filter { !$0.isEmpty }
        let tail = lines.suffix(8).joined(separator: "\n")
        record("daemon 输出末尾：\n\(tail.isEmpty ? "（空）" : tail)")
    }
}