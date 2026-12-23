// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// [T-webkit-profile-repair] 把 iOS 15 的前提条件还给 jbroot 版。
///
/// iOS 16 起，每个 WebContent 子进程都要由宿主演它自己的沙箱 profile：
/// WebKit 读一份 `.sb` 交给子进程去 `sandbox_init`。profile 打不开，WebContent
/// 就 19 毫秒退出，表现成"白页 / 一打开就终止"。
///
/// roothide 把宿主装进 `/var/containers/Bundle/Application/.jbroot-<id>/`，并把
/// 宿主的根视图重定向到 jbroot。于是那些**真实存在**的路径在宿主眼里落到 jbroot
/// 内，那里是空的 —— 文件"不见了"。
///
/// 同一份 deb 在 iOS 15.1 上浏览器正常，是因为那一代 WebKit 不依赖这条按路径
/// 加载的流程。把真实根的那份 `.sb` 按同样的相对路径补进 jbroot，就等于把 15.1
/// 的条件搬回来：WebKit 打开的是同一份内容，沙箱也不是同一个进程，语义不变。
///
/// 位置不写死：iOS 16.1.1 实测 `/System/Library/Sandbox` 不存在，
/// `/System/Cryptexes/OS/System/Library` 存在但也没有 `Sandbox`。所以这里既枚举
/// 已知的 Sandbox/Profiles 目录（含 Cryptex 变体），也在 `WebKit.framework`
/// （含 Cryptex 版本）里递归找 `.sb` —— 文件在哪儿就把那儿补一份。
enum WebKitProfileRepair {
    private static let log = AppLogger(category: "WebKitRepair")
    private static let marker = "Library/Logs/WebKitProfileRepair.txt"

    /// 可能存放 `.sb` 的目录（相对真实根）。
    private static let knownDirectories = [
        "/System/Library/Sandbox/Profiles",
        "/System/Cryptexes/OS/System/Library/Sandbox/Profiles",
        "/System/Cryptexes/App/System/Library/Sandbox/Profiles",
        "/private/preboot/Cryptexes/OS/System/Library/Sandbox/Profiles",
        "/private/preboot/Cryptexes/App/System/Library/Sandbox/Profiles",
    ]

    /// WebKit 自带的沙箱 profile 可能就躺在 framework 里（XPC service bundle 内）。
    private static let frameworkDirectories = [
        "/System/Library/Frameworks/WebKit.framework",
        "/System/Cryptexes/App/System/Library/Frameworks/WebKit.framework",
        "/System/Cryptexes/OS/System/Library/Frameworks/WebKit.framework",
    ]

    /// 最近一次尝试的结论，诊断页直接读它。
    private(set) static var lastResult = "尚未执行"

    @discardableResult
    static func runIfNeeded() -> String {
        let result = perform()
        lastResult = result
        if result != "非 jbroot 安装，无需修复" {
            log.info("[WebKitRepair] \(result)")
        }
        writeMarker(result)
        return result
    }

    private static func perform() -> String {
        guard let jbroot = jbrootPrefix else {
            return "非 jbroot 安装，无需修复"
        }
        let fm = FileManager.default
        let files = candidateProfileFiles(jbroot: jbroot)
        guard !files.isEmpty else {
            return "未发现任何 .sb（Sandbox/Profiles 与 WebKit.framework 都没有）"
        }
        var copied: [String] = []
        var skipped = 0
        var failed: [String] = []
        var detail: [String] = []
        for rel in files {
            let destination = jbroot + rel
            if fm.fileExists(atPath: destination) {
                skipped += 1
                detail.append("已存在 \(rel)")
                continue
            }
            guard let source = firstExistingFile(rel, jbroot: jbroot) else {
                failed.append(rel)
                detail.append("无源 \(rel)")
                continue
            }
            let parent = (destination as NSString).deletingLastPathComponent
            do {
                try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
                try fm.copyItem(atPath: source, toPath: destination)
                copied.append(rel)
                detail.append("已补 \(rel) ← \(source)")
            } catch {
                failed.append(rel)
                let ns = error as NSError
                let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? ns.code
                detail.append("失败 \(rel) errno=\(posix) \(error.localizedDescription)")
            }
        }
        // 完整明细写进 Library/Logs/WebKitProfileRepair.txt，诊断包会带上；
        // 探针那一行只留摘要，够判断"补没补上、卡在哪一步"。
        detail.append(xpcSandboxHint(jbroot: jbroot))
        writeDetail(detail.joined(separator: "\n"))
        let summary = "候选 \(files.count) · 已存在 \(skipped) · 已补 \(copied.count) · 失败 \(failed.count)"
        if copied.isEmpty, skipped == 0, let first = failed.first {
            return summary + "（首个：\(first)）"
        }
        return summary
    }

    /// 现场找出真实存在的 `.sb`，用相对真实根的路径表示。
    private static func candidateProfileFiles(jbroot: String) -> [String] {
        var out: [String] = []
        // 1) 已知目录：枚举里面的 .sb（含 Cryptexes 下现发现的子目录）。
        for directory in discoveredDirectories(jbroot: jbroot) {
            guard let real = firstReadableDirectory(directory, jbroot: jbroot),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: real) else { continue }
            for name in names where name.hasSuffix(".sb") {
                out.append(directory + "/" + name)
            }
        }
        // 2) WebKit.framework 内递归找 .sb。
        for framework in frameworkDirectories {
            guard let real = firstReadableDirectory(framework, jbroot: jbroot) else { continue }
            for relative in sbFiles(under: real, depth: 3) {
                out.append(framework + relative)
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// 已知目录 + Cryptexes 下实际存在的子目录拼出来的 Sandbox/Profiles。
    private static func discoveredDirectories(jbroot: String) -> [String] {
        var out = knownDirectories
        for base in ["/System/Cryptexes", "/private/preboot/Cryptexes", "/private/preboot"] {
            for name in entries(ofRelative: base, jbroot: jbroot) {
                out.append("\(base)/\(name)/System/Library/Sandbox/Profiles")
                for sub in entries(ofRelative: "\(base)/\(name)/System/Library", jbroot: jbroot)
                where sub.lowercased().hasPrefix("sandbox") {
                    out.append("\(base)/\(name)/System/Library/\(sub)/Profiles")
                }
            }
        }
        for sub in entries(ofRelative: "/System/Library", jbroot: jbroot)
        where sub.lowercased().hasPrefix("sandbox") {
            out.append("/System/Library/\(sub)/Profiles")
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// WebContent 的 XPC bundle 里 Info.plist 的沙箱相关键：iOS 16 可能不读外部
    /// `.sb`，而是把 profile 名写在 XPCService/SandboxProfile 上。读出来放进诊断，
    /// 比继续猜路径有用。
    private static func xpcSandboxHint(jbroot: String) -> String {
        let bundles = [
            "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Info.plist",
            "/System/Cryptexes/App/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Info.plist",
            "/System/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Info.plist",
            "/private/preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Info.plist",
            "/private/preboot/Cryptexes/App/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Info.plist",
        ]
        for rel in bundles {
            guard let path = firstExistingFile(rel, jbroot: jbroot),
                  FileManager.default.isReadableFile(atPath: path),
                  let data = FileManager.default.contents(atPath: path),
                  let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
                  let plist = raw as? [String: Any]
            else { continue }
            let keys = plist.keys.sorted().joined(separator: ",")
            var sandboxBits: [String] = []
            for (key, value) in plist where key.lowercased().contains("sandbox") || key.lowercased().contains("profile") {
                sandboxBits.append("\(key)=\(value)")
            }
            if let xpc = plist["XPCService"] as? [String: Any] {
                for (key, value) in xpc where key.lowercased().contains("sandbox") || key.lowercased().contains("profile") || key.lowercased().contains("environment") {
                    sandboxBits.append("XPCService.\(key)=\(value)")
                }
            }
            return "WebContent.xpc Info.plist（\(rel)）keys=\(keys)；沙箱键：\(sandboxBits.isEmpty ? "无" : sandboxBits.joined(separator: " | "))"
        }
        return "WebContent.xpc Info.plist 未找到（试了 \(bundles.count) 个位置）"
    }

    /// 目录下递归找 `.sb`，返回相对该目录的路径（以 "/" 开头）。
    private static func sbFiles(under directory: String, depth: Int) -> [String] {
        guard depth >= 0,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        var out: [String] = []
        for name in names {
            let full = directory + "/" + name
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                for sub in sbFiles(under: full, depth: depth - 1) {
                    out.append("/" + name + sub)
                }
            } else if name.hasSuffix(".sb") {
                out.append("/" + name)
            }
        }
        return out
    }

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

    private static func firstExistingFile(_ rel: String, jbroot: String) -> String? {
        for candidate in sourceCandidates(rel: rel, jbroot: jbroot) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
               !isDirectory.boolValue {
                return candidate
            }
        }
        return nil
    }

    /// 源候选：先真实路径（未重定向的进程视角），再从未规范化的穿越路径绕回真实根。
    ///
    /// 穿越路径用的是 `.jbroot-<id>` 容器自身的位置：向上五级就是 `/`，内核按
    /// `..` 解析到真实 inode；字符串不以 `/System` 开头，roothide 的路径重写
    /// 不会把它折回 jbroot。
    private static func sourceCandidates(rel: String, jbroot: String) -> [String] {
        var out: [String] = [rel]
        for up in 5 ... 7 {
            let dots = Array(repeating: "..", count: up).joined(separator: "/")
            out.append(jbroot + "/" + dots + rel)
        }
        out.append("/var/jb/../../../../../" + String(rel.dropFirst()))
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

    private static var detailURL: URL? {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/WebKitProfileRepair-detail.txt")
    }

    private static func writeDetail(_ text: String) {
        guard let url = detailURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let body = "== \(stamp)\n\(text)\n\n"
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(body.utf8))
        }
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