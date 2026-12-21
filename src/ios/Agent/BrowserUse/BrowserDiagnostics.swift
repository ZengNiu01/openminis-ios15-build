import Foundation
import UIKit

/// Structured environment report attached to a -3001 termination.
///
/// The one-line version answered "is this memory?" and nothing else. This one
/// answers the question that actually decides the fix — did WebKit refuse to
/// start the WebContent process, or start it and lose it — using only facts the
/// app can read for itself. This failure leaves no crash report and no jetsam
/// entry, so an external log is not available to fall back on.
///
/// The decisive lines are:
///   * 【权益】 — whether the shipped entitlements are actually in force. An app
///     that carries no-sandbox but reads as "无" is not running the signature we
///     think it is, and no amount of WebKit-side work will help.
///   * 【页面阶段】 — whether the load ever reached the content process. "尚未
///     开始加载" means it was never given the chance; "已提交渲染" means it
///     started and died later, which is a different fault.
///   * 【系统日志】 — whether the system reclaimed the process (jetsam writes a
///     record; a refused start writes nothing).
enum BrowserDiagnostics {

    /// One multi-line block, grouped so a glance is enough. Values that cannot
    /// be read say so instead of being omitted: a missing line reads as "fine".
    static func terminationReport(
        attempts: Int,
        interval: TimeInterval?,
        usesMemoryStore: Bool,
        poolRotated: Bool,
        snapshot: BrowserResourceMonitor.Snapshot,
        sawProvisionalStart: Bool,
        sawCommit: Bool
    ) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let device = UIDevice.current

        var lines: [String] = []

        lines.append("【系统】iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            + " · \(device.model) · 机身温度 \(thermalText(snapshot.thermalState))"
            + " · 低电量模式 \(snapshot.lowPowerMode ? "开" : "关")")

        lines.append("【进程】第 \(attempts) 次终止 · 距上次 "
            + (interval.map { String(format: "%.2f 秒", $0) } ?? "未知")
            + " · 数据存储 \(usesMemoryStore ? "仅内存" : "持久化")"
            + " · 网页进程池 \(poolRotated ? "已重建" : "未重建")")

        lines.append("【内存】本应用 \(snapshot.appMemoryMB) MB"
            + " · 还可分配 \(snapshot.appAvailableMemoryMB) MB"
            + " · CPU \(String(format: "%.0f", snapshot.appCPUPercent))%")

        // Sandbox evidence by file access. The app's own bundle is the honest
        // probe: on a roothide install the bundle sits under
        // .jbroot-<hash>/Applications, so a hardcoded /Applications check
        // answers false for a perfectly installed app and reports "sandboxed"
        // when it is not — exactly what the 1.15.22 report printed.
        let ownBundleReadable = FileManager.default.isReadableFile(
            atPath: Bundle.main.bundlePath + "/Info.plist")
        let applicationsReadable = FileManager.default.isReadableFile(
            atPath: "/Applications/ZengniuMinis.app/Info.plist")
        let globalPrefsReadable = FileManager.default.isReadableFile(
            atPath: "/private/var/mobile/Library/Preferences/.GlobalPreferences.plist")
        let containerWritable = isContainerWritable()
        lines.append("【沙盒】自身包 \(ownBundleReadable ? "可读" : "不可读")"
            + " · /Applications \(applicationsReadable ? "可读" : "不可读")"
            + " · 系统偏好 \(globalPrefsReadable ? "可读" : "不可读")"
            + " · 数据容器 \(containerWritable ? "可写" : "不可写")"
            + " → \(ownBundleReadable && globalPrefsReadable ? "无沙盒已生效" : "无沙盒未生效")")

        // The signature's own view of the same question. Disagreement with the
        // line above means the kernel and the signature are not saying the same
        // thing, which is worth knowing before changing anything.
        let noSandbox = entitlementPresent("com.apple.private.security.no-sandbox")
        let platform = entitlementPresent("platform-application")
        let webkitClient = entitlementPresent("com.apple.private.WebKit")
        func mark(_ value: Bool?) -> String {
            switch value {
            case .some(true): return "有"
            case .some(false): return "无"
            case .none: return "读取失败"
            }
        }
        lines.append("【权益】无沙盒 \(mark(noSandbox))"
            + " · platform-application \(mark(platform))"
            + " · WebKit 客户端 \(mark(webkitClient))")

        let profile = Bundle.main.bundlePath + "/embedded.mobileprovision"
        lines.append("【签名】包名 \(Bundle.main.bundleIdentifier ?? "未知")"
            + " · 路径 \(Bundle.main.bundlePath)"
            + " · 描述文件 \(FileManager.default.fileExists(atPath: profile) ? "有" : "无")"
            + " · 主程序可执行 \(Bundle.main.executablePath.map { FileManager.default.isExecutableFile(atPath: $0) ? "是" : "否" } ?? "未知")")

        // Which bootstrap is in play changes where files live and which sandbox
        // rules apply, so it is worth stating rather than inferring later.
        lines.append("【环境】引导 \(bootstrapText()) · WebKit 版本 \(webkitVersion())")

        // The load's progress at the moment of death.
        let stage: String
        if sawCommit {
            stage = "已提交渲染（进程起来过）"
        } else if sawProvisionalStart {
            stage = "已开始加载，未渲染"
        } else {
            stage = "尚未开始加载（进程未响应）"
        }
        lines.append("【页面阶段】\(stage)")

        lines.append("【系统日志】" + recentJetsamText())

        return lines.joined(separator: "\n")
    }

    // MARK: - Environment probes

    /// `ProcessInfo.thermalState` arrives as a plain string; the UI is Chinese.
    private static func thermalText(_ state: String) -> String {
        switch state.lowercased() {
        case "nominal": return "正常"
        case "fair": return "偏热"
        case "serious": return "较热"
        case "critical": return "过热"
        default: return state
        }
    }

    /// Which bootstrap the app runs under, plus where its REAL diagnostics
    /// directory lives.
    ///
    /// roothide keeps an app under a randomized `.jbroot-<hex>` root, so the
    /// system path the app prints (`/var/mobile/Library/Logs/…`) can be a
    /// vroot view of a directory that exists somewhere else — the 1.15.40
    /// report answered "诊断报告目录不可读（沙盒限制）" while the app was in fact
    /// unsandboxed. Printing both the root and whether its copy is readable
    /// stops that line from being read as "sandboxed" when it is not.
    static func bootstrapLine() -> String {
        let fm = FileManager.default
        let systemDir = "/var/mobile/Library/Logs/DiagnosticReports"
        let systemReadable = fm.isReadableFile(atPath: systemDir)
        let bundle = Bundle.main.bundlePath
        guard let marker = bundle.range(of: "/.jbroot-") else {
            return "引导 \(bootstrapText()) · 无 .jbroot 前缀 · 系统诊断目录\(systemReadable ? "可读" : "不可读")"
        }
        let component = bundle[marker.lowerBound...].split(separator: "/").first.map(String.init) ?? ".jbroot"
        let root = String(bundle[..<marker.lowerBound]) + component
        let altDir = root + "/var/mobile/Library/Logs/DiagnosticReports"
        let alt: String
        if let names = try? fm.contentsOfDirectory(atPath: altDir) {
            alt = "可读，JetsamEvent \(names.filter { $0.hasPrefix("JetsamEvent") }.count) 份"
        } else {
            alt = "不可读"
        }
        return "引导 \(bootstrapText()) · 虚拟根 \(root)"
            + " · 系统诊断目录\(systemReadable ? "可读" : "不可读")"
            + " · 虚拟根诊断目录\(alt)"
    }

    private static func bootstrapText() -> String {
        let fm = FileManager.default
        if fm.fileExists(atPath: "/var/jb") { return "rootless（/var/jb）" }
        let base = "/var/containers/Bundle/Application"
        if let items = try? fm.contentsOfDirectory(atPath: base),
           items.contains(where: { $0.hasPrefix(".jbroot-") }) {
            return "roothide（jbroot）"
        }
        if fm.fileExists(atPath: "/usr/lib/libhooker.dylib") { return "roothide（libhooker）" }
        return "未知"
    }

    private static func webkitVersion() -> String {
        let path = "/System/Library/Frameworks/WebKit.framework/Info.plist"
        guard let dict = NSDictionary(contentsOfFile: path),
              let version = dict["CFBundleVersion"] as? String else { return "未知" }
        return version
    }

    /// Ask the kernel what the signature actually grants.
    ///
    /// SecTaskCreateFromSelf is private, so it is resolved at runtime rather
    /// than linked: a missing symbol must degrade to "读取失败", not stop the
    /// app from launching.
    private static func entitlementPresent(_ key: String) -> Bool? {
        typealias CreateFn = @convention(c) (CFAllocator?) -> CFTypeRef?
        typealias CopyFn = @convention(c) (CFTypeRef?, CFString,
                                           UnsafeMutablePointer<Unmanaged<CFError>?>?) -> CFTypeRef?
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let createSymbol = dlsym(handle, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(handle, "SecTaskCopyValueForEntitlement") else { return nil }
        let create = unsafeBitCast(createSymbol, to: CreateFn.self)
        let copy = unsafeBitCast(copySymbol, to: CopyFn.self)
        guard let task = create(nil) else { return nil }
        // String bridges to CFString directly; going through NSString would
        // hand the C function a different type.
        return copy(task, key as CFString, nil) != nil
    }

    /// Whether the system recorded a memory kill for WebContent.
    ///
    /// This is the one fact that tells "the system reclaimed it" apart from "it
    /// never started": jetsam writes an .ips file, a refused start writes
    /// nothing. Only the newest few files are opened, and only their first few
    /// KB, because the reports are large and this runs on the main actor while
    /// the user is looking at an error card.
    private static func recentJetsamText() -> String {
        let dir = "/var/mobile/Library/Logs/DiagnosticReports"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
            return "诊断报告目录不可读（沙盒限制，无法据此判断）"
        }
        let jetsam = names.filter { $0.hasPrefix("JetsamEvent") }.sorted().suffix(3)
        if jetsam.isEmpty { return "近期没有内存回收记录" }

        var withWebContent = 0
        for name in jetsam {
            let path = dir + "/" + name
            guard let handle = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? handle.close() }
            // `try?` flattens the double optional Swift would otherwise build
            // from a throwing call that already returns Data?, so this binds
            // Data directly. Binding it twice does not compile.
            guard let head = try? handle.read(upToCount: 8192),
                  let text = String(data: head, encoding: .utf8) else { continue }
            if text.contains("WebContent") { withWebContent += 1 }
        }
        return "最近 \(jetsam.count) 份内存回收记录，其中 \(withWebContent) 份涉及网页进程"
    }

    /// Write and remove a probe file in the app's own container. A container
    /// that cannot be written is a plausible reason for a content process to be
    /// refused, and it is cheap to prove either way.
    private static func isContainerWritable() -> Bool {
        let fm = FileManager.default
        guard let dir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        let probe = dir.appendingPathComponent(".minis-write-probe")
        do {
            try Data("x".utf8).write(to: probe, options: .atomic)
            try? fm.removeItem(at: probe)
            return true
        } catch {
            return false
        }
    }
}
