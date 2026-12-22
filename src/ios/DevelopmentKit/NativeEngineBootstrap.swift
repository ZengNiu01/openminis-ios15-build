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
    private static var lastSpawnAt = Date.distantPast
    private static let respawnCooldown: TimeInterval = 6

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

        guard let path = locateDaemon() else {
            NSLog("[EngineBootstrap] daemon not found on any known path")
            return false
        }
        let ok = spawn(path: path)
        NSLog("[EngineBootstrap] spawn %@ -> %@", path, ok ? "ok" : "failed")
        return ok
    }

    /// 候选顺序：app bundle 内（若曾复制进去）→ jbroot → 真实根。
    static func locateDaemon() -> String? {
        let suffix = "/usr/libexec/zengniu-minis-devkitd"
        var candidates: [String] = [Bundle.main.bundlePath + suffix]
        let fm = FileManager.default
        for root in ["/var/containers/Bundle/Application", "/private/var/containers/Bundle/Application"] {
            let base = URL(fileURLWithPath: root, isDirectory: true)
            for entry in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
            where entry.lastPathComponent.hasPrefix(".jbroot-") {
                candidates.append(entry.path + suffix)
            }
        }
        candidates.append(suffix)
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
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
            NSLog("[EngineBootstrap] posix_spawn errno=%d (%s)", result, strerror(result))
            return false
        }
        return pid > 0
    }
}