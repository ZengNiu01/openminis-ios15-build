// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// [T-webkit-profile-repair] 把 iOS 15 的前提条件还给 jbroot 版。
///
/// iOS 16 起，每个 WebContent 子进程都要由宿主演它自己的沙箱 profile：
/// WebKit 打开系统里的 `Sandbox/Profiles/com.apple.WebKit.WebContent.sb`，
/// 把内容交给子进程去 `sandbox_init`。profile 打不开，WebContent 就 19 毫秒退出，
/// 表现成"白页 / 一打开就终止"。
///
/// roothide 把宿主装进 `/var/containers/Bundle/Application/.jbroot-<id>/`，并把
/// 宿主的根视图重定向到 jbroot。于是那些**真实存在**的路径在宿主眼里落到 jbroot
/// 内，那里是空的 —— 文件"不见了"。
///
/// 同一份 deb 在 iOS 15.1 上浏览器正常，是因为那一代 WebKit 不依赖这条按路径
/// 加载的流程。把真实根的 profile 目录按同样的相对路径补进 jbroot，就等于把
/// 15.1 的条件搬回来：WebKit 打开的是同一份内容，沙箱也不是同一个进程，语义不变。
///
/// 路径要试两组：iOS 16 把 WebKit 及一部分系统组件放进了 Cryptex，
/// `Sandbox/Profiles` 可能落在 `/System/Cryptexes/OS/...` 或
/// `/private/preboot/Cryptexes/OS/...` 下，而不是老的 `/System/Library/...`。
enum WebKitProfileRepair {
    private static let log = AppLogger(category: "WebKitRepair")
    private static let sentinel = "com.apple.WebKit.WebContent.sb"
    private static let marker = "Library/Logs/WebKitProfileRepair.txt"

    /// 相对路径：先给已知的固定位置，再在 Cryptex 里现场发现。
    ///
    /// 实测 iOS 16.1.1 上 `/System/Cryptexes/OS/System/Library` 存在但没有
    /// `Sandbox`：WebKit 属于 App cryptex，profile 不一定在 OS cryptex 下。
    /// 与其猜，不如把 Cryptex 的子目录列一遍，找真正含 `WebContent.sb` 的那处。
    private static func profileRelativePaths(jbroot: String) -> [String] {
        var out: [String] = [
            "/System/Library/Sandbox/Profiles",
            "/System/Cryptexes/OS/System/Library/Sandbox/Profiles",
            "/System/Cryptexes/App/System/Library/Sandbox/Profiles",
            "/private/preboot/Cryptexes/OS/System/Library/Sandbox/Profiles",
            "/private/preboot/Cryptexes/App/System/Library/Sandbox/Profiles",
        ]
        // Cryptexes 下面实际有哪些条目（App / OS / 新名字），拼出各自的 Sandbox 路径。
        for base in ["/System/Cryptexes", "/private/preboot/Cryptexes", "/private/preboot"] {
            for name in entries(ofRelative: base, jbroot: jbroot) {
                out.append("\(base)/\(name)/System/Library/Sandbox/Profiles")
                for sub in entries(ofRelative: "\(base)/\(name)/System/Library", jbroot: jbroot)
                where sub.lowercased().hasPrefix("sandbox") {
                    out.append("\(base)/\(name)/System/Library/\(sub)/Profiles")
                }
            }
        }
        // 真实根的 /System/Library 下若还有 Sandbox* 目录，也一并试。
        for sub in entries(ofRelative: "/System/Library", jbroot: jbroot)
        where sub.lowercased().hasPrefix("sandbox") {
            out.append("/System/Library/\(sub)/Profiles")
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// 用一个可读的视角列某个真实目录（穿越优先）。
    private static func entries(ofRelative rel: String, jbroot: String) -> [String] {
        guard let path = firstReadableDirectory(rel, jbroot: jbroot) else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    }

    private static func firstReadableDirectory(_ rel: String, jbroot: String) -> String? {
        for candidate in sourceCandidates(rel: rel, jbroot: jbroot) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return candidate
            }
        }
        return nil
    }

    /// 最近一次尝试的结论，诊断页直接读它。
    private(set) static var lastResult = "尚未执行"

    @discardableResult
    static func runIfNeeded() -> String {
        let result = perform()
        lastResult = result
        if result.hasPrefix("已存在") == false, result != "非 jbroot 安装，无需修复" {
            log.info("[WebKitRepair] \(result)")
        }
        writeMarker(result)
        return result
    }

    private static func perform() -> String {
        guard let jbroot = jbrootPrefix else {
            return "非 jbroot 安装，无需修复"
        }
        var lines: [String] = []
        for rel in profileRelativePaths(jbroot: jbroot) {
            let destination = jbroot + rel
            if isSentinelReadable(in: destination) {
                lines.append("\(rel)：已存在")
                continue
            }
            let sources = sourceCandidates(rel: rel, jbroot: jbroot)
            guard let source = sources.first(where: { isSentinelReadable(in: $0) }) else {
                lines.append("\(rel)：没有可用的源")
                continue
            }
            if copyAll(from: source, to: destination) {
                lines.append("\(rel)：从 \(source) 补齐")
            } else {
                lines.append("\(rel)：复制失败（源 \(source)）")
            }
        }
        // 诊断页是一行展示：只留成功的条目；全失败时给出尝试条数与前两条，
        // 既能看出"补上了没有"，也不会把整页撑满。
        let successes = lines.filter { $0.contains("已存在") || $0.contains("补齐") }
        if !successes.isEmpty {
            return successes.joined(separator: " · ")
        }
        return "未找到 profile（尝试 \(lines.count) 条）：" + lines.prefix(2).joined(separator: " · ")
    }

    /// 目标在宿主视图里可读（存在且非空）。只用非 throwing 的读，避免误判。
    private static func isSentinelReadable(in directory: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: directory + "/" + sentinel) else { return false }
        defer { try? handle.close() }
        return handle.readData(ofLength: 16).count > 0
    }

    /// 源候选：先真实路径（未重定向的进程视角），再从未规范化的穿越路径绕回真实根。
    ///
    /// 穿越路径用的是 `.jbroot-<id>` 容器自身的位置：向上五级就是 `/`，内核按
    /// `..` 解析到真实 inode；字符串不以 `/System` 开头，roothide 的路径重写
    /// 不会把它折回 jbroot。哪条能读到 `.sb` 就用哪条。
    private static func sourceCandidates(rel: String, jbroot: String) -> [String] {
        var out: [String] = [rel]
        for up in 5 ... 7 {
            let dots = Array(repeating: "..", count: up).joined(separator: "/")
            out.append(jbroot + "/" + dots + rel)
        }
        out.append("/var/jb/../../../../../" + String(rel.dropFirst()))
        return out
    }

    private static func copyAll(from source: String, to destination: String) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: destination, withIntermediateDirectories: true)
        guard let names = try? fm.contentsOfDirectory(atPath: source), !names.isEmpty else {
            return false
        }
        var copied = 0
        for name in names {
            let target = destination + "/" + name
            if fm.fileExists(atPath: target) { continue }
            if (try? fm.copyItem(atPath: source + "/" + name, toPath: target)) != nil {
                copied += 1
            }
        }
        return copied > 0 || isSentinelReadable(in: destination)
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