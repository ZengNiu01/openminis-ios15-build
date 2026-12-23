// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// [T-webkit-profile-repair] 把 iOS 15 的前提条件还给 jbroot 版。
///
/// iOS 16 起，每个 WebContent 子进程都要由宿主演它自己的沙箱 profile：
/// WebKit 打开 `/System/Library/Sandbox/Profiles/com.apple.WebKit.WebContent.sb`，
/// 把内容交给子进程去 `sandbox_init`。profile 打不开，WebContent 就 19 毫秒退出，
/// 表现成"白页 / 一打开就终止"。
///
/// roothide 把宿主装进 `/var/containers/Bundle/Application/.jbroot-<id>/`，并把
/// 宿主的根视图重定向到 jbroot。于是上面这个**真实存在的**路径在宿主眼里落到
/// jbroot 内，那里没有 `System/Library/Sandbox/Profiles` —— 文件"不见了"。
///
/// 同一份 deb 在 iOS 15.1 上浏览器正常，是因为那一代 WebKit 不依赖这条按路径
/// 加载的流程。把真实根的 profile 目录补进 jbroot，就等于把 15.1 的条件搬回来：
/// WebKit 打开的是同一份内容，沙箱编译的也不是同一个进程，语义不变。
///
/// 只在"目标缺失"时动作，已存在（TrollStore 安装、非 jbroot 环境）直接不动。
enum WebKitProfileRepair {
    private static let log = AppLogger(category: "WebKitRepair")
    private static let profiles = "/System/Library/Sandbox/Profiles"
    private static let sentinel = "com.apple.WebKit.WebContent.sb"
    private static let marker = "Library/Logs/WebKitProfileRepair.txt"

    /// 最近一次尝试的结论，诊断页直接读它。
    private(set) static var lastResult = "尚未执行"

    @discardableResult
    static func runIfNeeded() -> String {
        let result = perform()
        lastResult = result
        if result != "已存在，无需修复" {
            log.info("[WebKitRepair] \(result)")
        }
        writeMarker(result)
        return result
    }

    private static func perform() -> String {
        let fm = FileManager.default
        if isSentinelReadable(in: profiles) {
            return "已存在，无需修复"
        }
        let sources = sourceCandidates()
        for source in sources where source != profiles {
            guard isSentinelReadable(in: source) else { continue }
            guard let names = try? fm.contentsOfDirectory(atPath: source), !names.isEmpty else { continue }
            do {
                try fm.createDirectory(atPath: profiles, withIntermediateDirectories: true)
            } catch {
                return "目标目录创建失败：\(error.localizedDescription)"
            }
            var copied = 0
            var failed = 0
            for name in names {
                let target = profiles + "/" + name
                if fm.fileExists(atPath: target) { continue }
                if (try? fm.copyItem(atPath: source + "/" + name, toPath: target)) != nil {
                    copied += 1
                } else {
                    failed += 1
                }
            }
            if isSentinelReadable(in: profiles) {
                return "已从 \(source) 补齐 \(copied) 项（失败 \(failed)）"
            }
            return "从 \(source) 复制 \(copied) 项后仍不可读（失败 \(failed)）"
        }
        return "找不到可用的 profile 源。已尝试：\n" + sources.joined(separator: "\n")
    }

    /// 目标在宿主视图里可读（存在且非空）。只用非 throwing 的读，避免误判。
    private static func isSentinelReadable(in directory: String) -> Bool {
        let path = directory + "/" + sentinel
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return handle.readData(ofLength: 16).count > 0
    }

    /// 源候选：先真实根（未重定向的进程视角），再从未规范化的穿越路径绕回真实根。
    ///
    /// 穿越路径用的是 `.jbroot-<id>` 容器自身的位置：向上五级就是 `/`，内核按
    /// `..` 解析到真实 inode；字符串不以 `/System` 开头，roothide 的路径重写
    /// 不会把它折回 jbroot。两条都试，哪条能读到 `.sb` 就用哪条。
    private static func sourceCandidates() -> [String] {
        var out: [String] = [profiles]
        if let jbroot = jbrootPrefix {
            for up in 5 ... 7 {
                let dots = Array(repeating: "..", count: up).joined(separator: "/")
                out.append(jbroot + "/" + dots + profiles)
            }
        }
        if let real = realRootThroughContainer() {
            out.append(real + profiles)
        }
        out.append("/var/jb/../../../../../" + String(profiles.dropFirst()))
        return out
    }

    /// 从自身的 bundle 路径截出 `.jbroot-<id>`（roothide 容器）。
    private static var jbrootPrefix: String? {
        let bundle = Bundle.main.bundlePath
        guard let range = bundle.range(of: ".jbroot-") else { return nil }
        var end = range.upperBound
        while end < bundle.endIndex, bundle[end] != "/" {
            end = bundle.index(after: end)
        }
        return String(bundle[bundle.startIndex ..< end])
    }

    /// `.jbroot-<id>` 之前的那一段（`/private/var/containers/Bundle/Application`），
    /// 它本身也在真实文件系统上；把它作为锚点向上回到 `/`。
    private static func realRootThroughContainer() -> String? {
        guard let jbroot = jbrootPrefix,
              let range = jbroot.range(of: "/.jbroot-") else { return nil }
        return String(jbroot[jbroot.startIndex ..< range.lowerBound])
    }

    private static func writeMarker(_ text: String) {
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            return
        }
        let url = library.appendingPathComponent(marker)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(text)\n"
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }
}