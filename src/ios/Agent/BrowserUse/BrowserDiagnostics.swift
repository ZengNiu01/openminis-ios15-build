import Foundation
import UIKit

/// Snapshot of the failing WKWebView captured BEFORE recovery mutates its
/// process pool or data store. This distinction is critical: the old report
/// described the post-failure fallback store, not the store the dead process
/// actually used.
struct WebContentTerminationContext {
    let tabID: Int?
    let managerID: String
    let webViewGeneration: UInt64
    let webViewAgeSeconds: TimeInterval
    let creationReason: String
    let processPoolGeneration: Int
    let processPoolObjectID: String
    let actualStorePersistent: Bool
    let managerStorePersistent: Bool
    let storePersistentAtWebViewCreation: Bool
    let memoryFallbackAlreadyActive: Bool
    let isLoading: Bool
    let requestedURL: URL?
    let currentURL: URL?
    let loadRequestAgeSeconds: TimeInterval?
    let sawProvisionalStart: Bool
    let sawCommit: Bool
    let sawFinish: Bool
    let lastEvent: String
    let lastEventAgeSeconds: TimeInterval
    let userAgentProfile: String
    let hasCustomUserAgent: Bool
    let javaScriptAllowed: Bool
    let userScriptCount: Int
    let lastNavigationError: String?
    let recentEvents: [String]
}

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

    /// Report the failing WebView state captured before automatic recovery.
    static func terminationReport(
        attempts: Int,
        interval: TimeInterval?,
        poolRotated: Bool,
        snapshot: BrowserResourceMonitor.Snapshot,
        context: WebContentTerminationContext,
        firstContext: WebContentTerminationContext?
    ) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let device = UIDevice.current
        var lines: [String] = []
        lines.append("【系统】iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · \(device.model) · 温度 \(thermalText(snapshot.thermalState)) · 低电量 \(snapshot.lowPowerMode ? "开" : "关")")
        lines.append("【终止回调】第 \(attempts) 次 · 间隔 \(interval.map { String(format: "%.3f 秒", $0) } ?? "未知") · tab=\(context.tabID.map(String.init) ?? "unknown") · manager=\(context.managerID) · webViewGeneration=\(context.webViewGeneration) · WebView存活 \(String(format: "%.3f 秒", context.webViewAgeSeconds))")
        lines.append("【失败前数据存储】实际WKWebView=\(context.actualStorePersistent ? "持久化" : "仅内存") · manager=\(context.managerStorePersistent ? "持久化" : "仅内存") · 本WebView创建时=\(context.storePersistentAtWebViewCreation ? "持久化" : "仅内存") · 内存回退此前已启用=\(context.memoryFallbackAlreadyActive ? "是" : "否")")
        if let firstContext {
            lines.append("【本轮首次失败快照】第1次实际存储=\(firstContext.actualStorePersistent ? "持久化" : "仅内存") · 创建存储=\(firstContext.storePersistentAtWebViewCreation ? "持久化" : "仅内存") · 页面阶段=\(firstContext.sawFinish ? "finished" : firstContext.sawCommit ? "committed" : firstContext.sawProvisionalStart ? "provisional" : "无导航回调") · URL=\(urlSummary(firstContext.currentURL ?? firstContext.requestedURL)) · WebView代次=\(firstContext.webViewGeneration)")
        }
        lines.append("【失败前加载】isLoading=\(context.isLoading) · 请求URL=\(urlSummary(context.requestedURL)) · WebViewURL=\(urlSummary(context.currentURL)) · 请求时间=\(context.loadRequestAgeSeconds.map { String(format: "%.3f 秒前", $0) } ?? "无")")
        let stage: String
        if context.sawFinish { stage = "didFinish 已到达（页面完整加载过）" }
        else if context.sawCommit { stage = "didCommit 已到达（已提交渲染）" }
        else if context.sawProvisionalStart { stage = "didStartProvisionalNavigation 已到达（开始但未提交）" }
        else { stage = "没有导航回调（空白新页也会如此，不能单凭此断定进程从未启动）" }
        lines.append("【页面阶段】\(stage)")
        lines.append("【最后WebKit事件】\(context.lastEvent) · \(String(format: "%.3f", context.lastEventAgeSeconds)) 秒前 · 创建原因=\(context.creationReason)")
        lines.append("【WKWebView配置】JS=\(context.javaScriptAllowed ? "启用" : "关闭") · userScripts=\(context.userScriptCount) · UA配置=\(context.userAgentProfile) · customUA=\(context.hasCustomUserAgent ? "是" : "否") · processPoolGeneration=\(context.processPoolGeneration) · poolObject=\(context.processPoolObjectID) · recoveryPoolRotated=\(poolRotated ? "是" : "否")")
        lines.append("【宿主资源】appMemory=\(snapshot.appMemoryMB) MB · appHeadroom=\(snapshot.appAvailableMemoryMB) MB · CPU=\(String(format: "%.0f", snapshot.appCPUPercent))%（不含独立WebContent进程）")
        let ownBundleReadable = FileManager.default.isReadableFile(atPath: Bundle.main.bundlePath + "/Info.plist")
        let applicationsReadable = FileManager.default.isReadableFile(atPath: "/Applications/ZengniuMinis.app/Info.plist")
        let globalPrefsReadable = FileManager.default.isReadableFile(atPath: "/private/var/mobile/Library/Preferences/.GlobalPreferences.plist")
        lines.append("【宿主沙盒探针】自身包=\(ownBundleReadable ? "可读" : "不可读") · /Applications=\(applicationsReadable ? "可读" : "不可读") · 系统偏好=\(globalPrefsReadable ? "可读" : "不可读") · 数据容器=\(isContainerWritable() ? "可写" : "不可写")")
        // [T-ios16-webcontent-jbroot] WebContent 存活仅 7ms 说明子进程在建立沙箱那一步
        // 就退出，而不是页面/内存/脚本问题。iOS 16 每个 WebContent 都要按
        // com.apple.WebKit.WebContent.sb 起沙箱；这里直接报告该 profile 的可读性与
        // 沙盒目录可枚举性，并暴露宿主可执行文件的真实路径 —— roothide 的 .jbroot
        // 重定向会让 profile 解析落到不存在的位置，那会和 7ms 立即退出完全吻合。
        lines.append("【WebKit沙盒探针】\(webKitSandboxProbe())")
        func mark(_ value: Bool?) -> String { value.map { $0 ? "有" : "无" } ?? "读取失败" }
        lines.append("【实际生效权益】no-sandbox=\(mark(entitlementPresent("com.apple.private.security.no-sandbox"))) · platform-application=\(mark(entitlementPresent("platform-application"))) · private.WebKit=\(mark(entitlementPresent("com.apple.private.WebKit"))) · application-identifier=\(mark(entitlementPresent("application-identifier"))) · com.apple.application-identifier=\(mark(entitlementPresent("com.apple.application-identifier")))")
        let profile = Bundle.main.bundlePath + "/embedded.mobileprovision"
        lines.append("【安装身份】bundleID=\(Bundle.main.bundleIdentifier ?? "未知") · appPath=\(Bundle.main.bundlePath) · 描述文件=\(FileManager.default.fileExists(atPath: profile) ? "有" : "无/ldid包") · 主程序可执行=\(Bundle.main.executablePath.map { FileManager.default.isExecutableFile(atPath: $0) ? "是" : "否" } ?? "未知")")
        lines.append("【环境】\(bootstrapLine()) · WebKit版本=\(webkitVersion())")
        lines.append("【最近导航NSError】\(context.lastNavigationError ?? "无（WebContent终止回调本身不提供NSError）")")
        if !context.recentEvents.isEmpty {
            lines.append("【最近WebKit事件（新→旧）】")
            lines.append(contentsOf: context.recentEvents.reversed().map { "  · \($0)" })
        }
        lines.append("【系统Jetsam】" + recentJetsamText())
        lines.append("【判断限制】WebKit不公开子进程PID/退出码；无导航回调不能单独证明进程未创建。")
        return lines.joined(separator: "\n")
    }

    /// [T-ios16-webcontent-jbroot] 报告 WebKit 子进程沙箱所依赖的文件是否可达。
    /// 只读探测，不改任何状态；失败全部以文字表达，不抛错。
    static func webKitSandboxProbe() -> String {
        let fm = FileManager.default
        func probeFile(_ path: String) -> String {
            guard fm.fileExists(atPath: path) else { return "不存在" }
            guard fm.isReadableFile(atPath: path) else { return "存在但不可读" }
            guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
                return "可读但打不开"
            }
            defer { try? handle.close() }
            // 用非 throwing 的 readData，避免 try? 对 Optional 返回值的展平歧义。
            let count = handle.readData(ofLength: 64).count
            return count > 0 ? "可读(\(count)B)" : "可读但为空"
        }
        let webContent = probeFile("/System/Library/Sandbox/Profiles/com.apple.WebKit.WebContent.sb")
        let networking = probeFile("/System/Library/Sandbox/Profiles/com.apple.WebKit.Networking.sb")
        var profilesDir = "不可枚举"
        if let items = try? fm.contentsOfDirectory(atPath: "/System/Library/Sandbox/Profiles") {
            profilesDir = "\(items.count)项"
        }
        let executable = Bundle.main.executablePath ?? "未知"
        let resolved = executable == "未知"
            ? "未知"
            : URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        let shortened = resolved.count > 80 ? "…" + String(resolved.suffix(72)) : resolved
        let inJbroot = Bundle.main.bundlePath.contains(".jbroot-") || resolved.contains(".jbroot-")
        // [T-webkit-real-home] 报的是**创建/加载窗口内实际替换了哪些键**，不是报告
        // 生成那一刻的环境。窗口内已经还原，读当前环境永远只会说"被重定向"，
        // 看不出替换到底有没有生效（1.15.68 的报告就因此误判过一次）。
        let applied = WebKitContainerEnvironment.lastAppliedKeys
        let forwarded: String
        if !applied.isEmpty {
            forwarded = "容器环境=窗口内已换真实路径(\(applied.joined(separator: ",")))"
        } else if WebKitContainerEnvironment.redirectedKeys.isEmpty {
            forwarded = "容器环境=真实路径"
        } else {
            forwarded = "容器环境=被重定向但未替换(\(WebKitContainerEnvironment.redirectedKeys.joined(separator: ",")))"
        }
        // [T-webkit-xpc-domain] 结论来自后台探测的缓存，这里不阻塞（报告在主线程生成）。
        let xpcDomain = WebContentXPCDomainProbe.latestResult
        return "WebContent.sb=\(webContent) · Networking.sb=\(networking) · Profiles目录=\(profilesDir) · 宿主在jbroot=\(inJbroot ? "是" : "否") · \(forwarded) · WebContent服务=\(xpcDomain) · 修复=\(WebKitProfileRepair.lastResult.replacingOccurrences(of: "\n", with: " · ")) · 注入环境=\(WebKitEnvironmentSanitizer.hadInjectionAtLaunch == true ? "启动时有，现已清理" : "无（或已清理）")\(WebKitEnvironmentSanitizer.hasInjectedEnvironment ? "·仍残留" : "") · exeReal=\(shortened)"
    }

    /// Keep origin, omit path/query/fragment/user-info which may contain secrets.
    static func urlSummary(_ url: URL?) -> String {
        guard let url else { return "无" }
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "有URL（无法解析）" }
        let origin = [c.scheme, c.host].compactMap { $0 }.joined(separator: "://")
        let query = c.query == nil ? "" : " · query已省略"
        let fragment = c.fragment == nil ? "" : " · fragment已省略"
        return (origin.isEmpty ? "有URL" : origin) + query + fragment
    }

    /// Preserve NSError domain/code/reason and userInfo key names; omit arbitrary
    /// values because they may include URLs, credentials, or request contents.
    static func errorSummary(_ error: Error) -> String {
        let ns = error as NSError
        let keys = ns.userInfo.keys.map { String(describing: $0) }.sorted().joined(separator: ",")
        var result = "domain=\(ns.domain) code=\(ns.code) description=\(clean(ns.localizedDescription))"
        if let reason = ns.localizedFailureReason, !reason.isEmpty { result += " reason=\(clean(reason))" }
        if let suggestion = ns.localizedRecoverySuggestion, !suggestion.isEmpty { result += " recovery=\(clean(suggestion))" }
        if let url = ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL { result += " failingURL=\(urlSummary(url))" }
        if let nested = ns.userInfo[NSUnderlyingErrorKey] as? NSError { result += " underlying=\(nested.domain)(\(nested.code)): \(clean(nested.localizedDescription))" }
        result += " userInfoKeys=[\(keys)]"
        return String(result.prefix(1_200))
    }

    private static func clean(_ value: String) -> String {
        let flattened = value.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let pattern = #"([A-Za-z][A-Za-z0-9+.-]*://[^\s?"<>]+)\?[^\s"<>]*"#
        let redacted: String
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(flattened.startIndex..<flattened.endIndex, in: flattened)
            redacted = regex.stringByReplacingMatches(in: flattened, range: range, withTemplate: "$1?[redacted]")
        } else {
            redacted = flattened
        }
        return String(redacted.prefix(320))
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
        // `marker` is the "/.jbroot-..." range, so the prefix excludes the
        // separator and the component starts with it. 1.15.43 printed
        // "Application.jbroot-<hex>" for that reason.
        let root = String(bundle[..<marker.lowerBound]) + "/" + component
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
