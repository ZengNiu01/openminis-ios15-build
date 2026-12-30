import SwiftUI
import Darwin
import UIKit
import WebKit
import Network
import UserNotifications

// MARK: - Report model

/// A plain, exportable diagnostic report. Everything here is evidence the app
/// can actually read on-device; fields that cannot be measured are reported as
/// "unavailable" instead of being guessed.
struct MinisDiagnosticReport: Identifiable {
    let id = UUID()
    let title: String
    let createdAt = Date()
    var lines: [String] = []
    var json: [String: Any] = [:]

    var text: String {
        var out = "Minis 诊断报告 · \(title)\n"
        out += "生成时间：\(ISO8601DateFormatter().string(from: createdAt))\n"
        out += "版本：\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"
        out += " (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))\n"
        out += String(repeating: "=", count: 48) + "\n"
        out += lines.joined(separator: "\n")
        return out
    }

    /// Write next to the app's diagnostics, so ShareLink can hand it out.
    func writeFile() -> URL? {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: createdAt)
            .replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent("minis-\(title)-\(stamp).txt")
        do {
            try text.data(using: .utf8)?.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

private func bytesText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private func recentLogLines(matching needles: [String], limit: Int = 120) -> [String] {
    let files = LoggingManager.shared.logFiles().sorted { $0.date > $1.date }.prefix(2)
    var found: [String] = []
    for file in files {
        let text = LoggingManager.shared.readLog(at: file.url)
        for line in text.split(separator: "\n").reversed() {
            let s = String(line)
            if needles.contains(where: { s.localizedCaseInsensitiveContains($0) }) {
                found.append(s)
                if found.count >= limit { return found.reversed() }
            }
        }
    }
    return found.reversed()
}

// MARK: - Browser diagnostics

@MainActor
final class BrowserDiagnosticsModel: ObservableObject {
    @Published var report: MinisDiagnosticReport?
    @Published var isCollecting = false

    private func timeline(_ raw: String) -> [String] {
        let legacy = #"time=\(timestamp) event=webkit-lifecycle \(safe)\n"#
        let text = raw.replacingOccurrences(of: legacy, with: "\n")
        let iso = ISO8601DateFormatter()
        var rows: [String] = []
        var counts: [String: Int] = [:]
        var lastIssue: String?
        let names = ["didStartProvisionalNavigation":"开始", "didCommit":"提交", "didFinish":"完成",
                     "didFail":"提交后失败", "didFailProvisionalNavigation":"提交前失败",
                     "webcontent-terminated":"内容进程终止", "page-state-blank-probe":"空白弱信号",
                     "webview-created":"创建视图", "process-pool-rotated":"更换进程池",
                     "website-data-store-switched":"切换数据存储", "sheet-visible":"面板显示"]
        var skipped = 0
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ")
            func field(_ key: String) -> String {
                guard let part = fields.first(where: { $0.hasPrefix(key + "=") }) else { return "" }
                return String(part.dropFirst(key.count + 1))
            }
            let stamp = field("time")
            guard line.hasPrefix("time="), stamp.count == 20, iso.date(from: stamp) != nil else { skipped += 1; continue }
            var event = field("event")
            if event == "webkit-lifecycle" {
                guard let part = fields.dropFirst(2).first(where: { $0.hasPrefix("event=") }) else { skipped += 1; continue }
                event = String(part.dropFirst(6))
            }
            // The callback and the monitor describe the same termination.
            if event == "webcontent-termination-callback" { continue }
            guard let label = names[event] else { continue }
            var detail = ""
            let failure = event == "didFail" || event == "didFailProvisionalNavigation"
            var cancelled = false
            if failure, let code = Int(field("code")) {
                let domain = field("error")
                if domain == "domain=NSURLErrorDomain" {
                    cancelled = code == -999
                    let reasons = [-999:"取消（可能被新请求替代）", -1001:"请求超时", -1003:"无法找到主机", -1004:"连接主机失败", -1005:"连接中断", -1006:"DNS 查找失败", -1009:"网络不可用", -1022:"ATS 限制", -1200:"安全连接失败", -1201:"证书日期异常", -1202:"证书不受信任", -1203:"未知根证书", -1204:"证书尚未生效"]
                    detail = " URL \(code) \(reasons[code] ?? "")"
                } else { detail = (domain == "domain=WKErrorDomain" ? " WebKit" : " 其他域") + " \(code)" }
            }
            let tab = Int(field("tab")).map { String($0) } ?? "?"
            let manager = field("manager")
            var context = "标签\(tab)"
            if manager.count == 8 && manager.allSatisfy({ $0.isHexDigit }) { context += " · \(manager)" }
            if let gen = UInt64(field("webViewGeneration")) { context += " · 视图代次\(gen)" }
            if let pool = UInt64(field("poolGeneration")) { context += " · 池代次\(pool)" }
            for key in ["app_mem", "app_avail_mem", "app_cpu", "age"] {
                let value = field(key)
                if !value.isEmpty && value.count < 18 && value.allSatisfy({ "0123456789.MB%s".contains($0) }) { detail += " \(key)=\(value)" }
            }
            let row = "\(stamp) \(context) · \(label)\(detail)"
            counts[cancelled ? "取消" : label, default: 0] += 1
            if (failure && !cancelled) || event == "webcontent-terminated" { lastIssue = row }
            rows.append(row)
        }
        var output = ["— 最近事件摘要（浏览器日志末尾最多 96 KiB）—"]
        if raw.contains(legacy) { output.append("检测到旧版占位记录，时间和事件不可恢复，已跳过。") }
        if skipped > 0 { output.append("残缺或无有效时间的行：\(skipped)，不纳入统计。") }
        if rows.isEmpty { return output + ["未读取到可解析的关键事件，不能据此排除异常。"] }
        output.append(counts.keys.sorted().map { "\($0) \(counts[$0] ?? 0)" }.joined(separator: " · "))
        if let lastIssue { output.append("最近一次非取消失败或终止：\(lastIssue)") }
        output.append("事件次数不是独立页面数。空白探测仅表示当时缺少 URL 和标题；进程终止不等于内存不足。")
        output.append("— 关键时间线（新到旧，显示 \(min(rows.count, 80))/\(rows.count)；age 是视图年龄，不是加载用时）—")
        output.append(contentsOf: rows.suffix(80).reversed())
        return output
    }

    private func pathSummary() async -> String {
        let updates = AsyncStream<String> { output in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "minis.browser.path.snapshot")
            output.onTermination = { _ in monitor.cancel() }
            monitor.pathUpdateHandler = { path in
                let kinds: [(NWInterface.InterfaceType, String)] = [(.wifi,"Wi-Fi"),(.cellular,"蜂窝"),(.wiredEthernet,"有线"),(.loopback,"回环"),(.other,"其他")]
                let names = kinds.filter { path.usesInterfaceType($0.0) }.map { $0.1 }
                let status = path.status == .satisfied ? "可用" : (path.status == .requiresConnection ? "需建立连接" : "不可用")
                output.yield("路径：\(status) · \(names.isEmpty ? "未识别接口" : names.joined(separator: "+"))\nIPv4：\(path.supportsIPv4) · IPv6：\(path.supportsIPv6) · DNS：\(path.supportsDNS)\n受限：\(path.isConstrained) · 高成本：\(path.isExpensive)")
                output.finish()
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) { output.finish() }
        }
        for await value in updates { return value }
        return "网络路径采样未返回（非断网结论）"
    }

    private func storageSummary() async -> [String] {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let updates = AsyncStream<String> { output in
            store.fetchDataRecords(ofTypes: types) { records in
                var totals: [String: Int] = [:]
                for record in records {
                    for type in record.dataTypes { totals[type, default: 0] += 1 }
                }
                let lines = totals.keys.sorted().map { "\($0)：\(totals[$0] ?? 0)" }
                output.yield((["网站数据记录：\(records.count)（各类型可重叠）"] + lines).joined(separator: "\n"))
            }
            store.httpCookieStore.getAllCookies { cookies in
                let secure = cookies.filter { $0.isSecure }.count
                let session = cookies.filter { $0.isSessionOnly }.count
                output.yield("Cookie：\(cookies.count) · Secure：\(secure) · 会话型：\(session)（可重叠）")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { output.finish() }
        }
        var result: [String] = []
        for await value in updates {
            result.append(value)
            if result.count == 2 { break }
        }
        if !result.contains(where: { $0.hasPrefix("网站") }) { result.append("网站数据：5 秒内未返回，数量未知") }
        if !result.contains(where: { $0.hasPrefix("Cookie") }) { result.append("Cookie：5 秒内未返回，数量未知") }
        return result.sorted()
    }

    func collect() async {
        guard !isCollecting else { return }
        isCollecting = true
        defer { isCollecting = false }
        var r = MinisDiagnosticReport(title: "内置浏览器")
        let snap = BrowserResourceMonitor.shared.snapshot()
        let fallback = BrowserSafariFallback.shared
        let route = fallback.isActive ? "应用内 Safari（手动浏览）" : "WKWebView（不表示检测通过）"
        let wkDeaths = BrowserResourceMonitor.shared.terminationCount
        let probeState = fallback.status
        let probeTrace = fallback.localProbeSummary
        let safariCount = fallback.presentationCount
        let safariResult = fallback.initialLoadStatus
        let tabs = BrowserTabPoolRegistry.shared.allTabSnapshots()
        let ats = Bundle.main.infoDictionary?["NSAppTransportSecurity"] as? [String: Any] ?? [:]
        let version = Bundle(for: WKWebView.self).infoDictionary?["CFBundleVersion"] as? String ?? "未知"
        let cpu = snap.appCPUPercent < 0 ? "未知" : String(format: "%.1f%%", snap.appCPUPercent)
        let memory = snap.appMemoryMB < 0 ? "未知" : "\(snap.appMemoryMB) MiB"
        r.lines = ["— 当前快照 · \(ISO8601DateFormatter().string(from: r.createdAt)) —",
            "手动浏览路径：\(route) · WK 状态：\(probeState)",
            "最近一次本地 HTML 探测：\(probeTrace)",
            "时间从探测发起算起，单位毫秒；回调耗时不等于系统进程寿命。未记录阶段不代表已通过。",
            "本次应用运行：标签 WebContent 终止记录 \(wkDeaths) 次（非独立进程数）",
            "本次应用运行：Safari 控制器创建 \(safariCount) 次 · 最近结果：\(safariResult)",
            "Safari 初始加载不验证页面显示、WK 脚本或自动截图。下方网站数据只统计默认 WK 存储。",
            "系统 \(UIDevice.current.systemVersion) · WebKit 构建 \(version) · \(snap.appState)",
            "应用占用 \(memory) · 应用可分配余量 \(snap.appAvailableMemoryMB) MiB · CPU \(cpu)（100% 为单核）",
            "以上不含 WebContent，无法推断网页进程内存。",
            "热状态 \(snap.thermalState) · 低电量模式 \(snap.lowPowerMode ? "开" : "关")",
            "标签池：\(tabs.count)/\(BrowserTabPoolRegistry.globalTabCap) · 加载中 \(tabs.filter { $0.isLoading }.count) · 占用中 \(tabs.filter { $0.inUse }.count)"]
        if let bg = snap.backgroundTimeRemaining { r.lines.append("后台剩余约 \(Int(bg)) 秒") }
        for tab in tabs.sorted(by: { $0.lastActivityAgo < $1.lastActivityAgo }) {
            r.lines.append("标签 \(tab.tabId)（编号按会话）· \(tab.isLoading ? "加载中" : "未在加载") · \(tab.inUse ? "占用" : "空闲") · 距活动 \(Int(max(0, tab.lastActivityAgo))) 秒 · 有网址 \(!tab.url.isEmpty) · 有标题 \(!tab.title.isEmpty)")
        }
        r.lines.append("— 网络路径与 ATS 声明（不代表目标网站可达）—")
        let pathText = await pathSummary()
        r.lines.append(pathText)
        guard !Task.isCancelled else { return }
        for key in ["NSAllowsArbitraryLoads", "NSAllowsArbitraryLoadsInWebContent", "NSAllowsLocalNetworking"] {
            let flag = (ats[key] as? Bool).map { $0 ? "是" : "否" } ?? "未声明"
            r.lines.append("\(key)：\(flag)")
        }
        r.lines.append("ATS 例外域数量：\((ats["NSExceptionDomains"] as? [String: Any])?.count ?? 0)")
        r.lines.append("— WebKit 默认持久化存储（不含临时存储）—")
        let storage = await storageSummary()
        guard !Task.isCancelled else { return }
        r.lines.append(contentsOf: storage)
        let events = BrowserResourceMonitor.shared.recentBrowserLog(maxBytes: 96 * 1024)
        let summary = timeline(events)
        let signals = recentLogLines(matching: ["[NavTiming] navigate_TIMEOUT", "[NavTiming] load_start", "[NavTiming] wait_returned"], limit: 120)
        let starts = signals.filter { $0.contains("[NavTiming] load_start") }.count
        let timeouts = signals.filter { $0.contains("[NavTiming] navigate_TIMEOUT") }.count
        r.lines.append("— 导航工具日志（最近两份日志，至多 120 条匹配行）—")
        r.lines.append("启动标记 \(starts) · 等待超时标记 \(timeouts)；等待结束不等于页面成功，未命中不代表从未发生。")
        r.lines.append("— 宿主环境 —")
        r.lines.append(BrowserDiagnostics.bootstrapLine().replacingOccurrences(of: #"虚拟根 /[^·]+"#, with: "虚拟根路径已省略 ", options: .regularExpression))
        r.lines.append(contentsOf: summary)
        r.json = ["appState": snap.appState, "thermal": snap.thermalState, "lowPower": snap.lowPowerMode,
                  "manualRoute": route, "wkStatus": probeState, "localProbe": probeTrace, "wkTerminations": wkDeaths,
                  "safariControllers": safariCount, "safariInitialLoad": safariResult,
                  "tabCount": tabs.count, "navigationTimeoutMarkers": timeouts, "storage": storage, "events": summary]
        report = r
    }
}

struct BrowserDiagnosticsView: View {
    @StateObject private var model = BrowserDiagnosticsModel()
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("本地只读诊断。网络路径不代表网站可达。报告不附网页地址、页面标题、Cookie 内容或原始日志。")
                    .font(.caption).foregroundStyle(.secondary)
                if model.isCollecting {
                    HStack(spacing: 10) { ProgressView(); Text("正在收集…") }
                }
                if let report = model.report, !model.isCollecting {
                    reportCard(report)
                } else if !model.isCollecting {
                    Button { Task { await model.collect() } } label: {
                        Label("开始诊断", systemImage: "stethoscope").frame(maxWidth: .infinity, minHeight: 48)
                    }.buttonStyle(.borderedProminent)
                }
                if let report = model.report, !model.isCollecting {
                    HStack(spacing: 12) {
                        Button { Task { await model.collect() } } label: {
                            Label("重新诊断", systemImage: "arrow.clockwise")
                        }.buttonStyle(.bordered).disabled(model.isCollecting)
                        Button {
                            UIPasteboard.general.string = report.text
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                        } label: {
                            Label(copied ? "已复制" : "复制报告", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }.buttonStyle(.bordered)
                        if let url = report.writeFile() {
                            MinisShareLink(item: url) { Label("导出", systemImage: "square.and.arrow.up") }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle("内置浏览器诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task { if model.report == nil { await model.collect() } }
    }

    @ViewBuilder
    private func reportCard(_ report: MinisDiagnosticReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(report.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - System notification diagnostics

@MainActor
final class NotificationDiagnosticsModel: ObservableObject {
    struct Snapshot {
        var authorization = "尚未读取"
        var alert = "—"
        var sound = "—"
        var badge = "—"
        var lockScreen = "—"
        var notificationCenter = "—"
        var timeSensitive = "—"
        var pending: [String] = []
        var delivered: [String] = []
        var cueEnabled = true
        var lastError: String?
        var pendingAttention = 0
    }

    @Published var snapshot = Snapshot()
    @Published var report: MinisDiagnosticReport?
    @Published var testState: String?
    @Published var isCollecting = false

    func collect() async {
        isCollecting = true
        defer { isCollecting = false }
        var s = Snapshot()
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        s.authorization = NotificationPermissionState.Status(settings.authorizationStatus).title
        s.alert = describe(settings.alertSetting)
        s.sound = describe(settings.soundSetting)
        s.badge = describe(settings.badgeSetting)
        s.lockScreen = describe(settings.lockScreenSetting)
        s.notificationCenter = describe(settings.notificationCenterSetting)
        if #available(iOS 15.0, *) { s.timeSensitive = describe(settings.timeSensitiveSetting) }
        let pending = await center.pendingNotificationRequests()
        s.pending = pending.map { "\($0.identifier) · \($0.content.title)" }
        let delivered = await center.deliveredNotifications()
        s.delivered = delivered.sorted { $0.date > $1.date }.map { "\($0.request.identifier) · \($0.request.content.title)" }
        s.cueEnabled = MinisCue.enabled
        s.lastError = NotificationPermissionState.shared.lastError
        s.pendingAttention = SessionAttentionCenter.shared.events.count
        snapshot = s

        var r = MinisDiagnosticReport(title: "系统通知")
        r.lines.append("— 授权 —")
        r.lines.append("授权状态：\(s.authorization)")
        r.lines.append(NotificationPermissionState.shared.status.explanation)
        r.lines.append("提醒：\(s.alert)；声音：\(s.sound)；角标：\(s.badge)")
        r.lines.append("锁屏：\(s.lockScreen)；通知中心：\(s.notificationCenter)；时效性：\(s.timeSensitive)")
        r.lines.append("应用内音效开关：\(s.cueEnabled ? "开" : "关")")
        r.lines.append("最近一次请求错误：\(s.lastError ?? "无")")
        r.lines.append("待处理应用内横幅事件：\(s.pendingAttention) 个")
        r.lines.append("")
        r.lines.append("— 待投递（\(s.pending.count)）—")
        r.lines.append(contentsOf: s.pending.isEmpty ? ["无"] : s.pending)
        r.lines.append("")
        r.lines.append("— 已投递（\(s.delivered.count)）—")
        r.lines.append(contentsOf: s.delivered.isEmpty ? ["无"] : s.delivered)
        r.json = [
            "authorization": s.authorization,
            "alert": s.alert, "sound": s.sound, "badge": s.badge,
            "pending": s.pending.count, "delivered": s.delivered.count,
            "cueEnabled": s.cueEnabled,
        ]
        report = r
    }

    /// Schedules a real local notification a few seconds out. The user is told
    /// to leave the app: iOS does not show a banner over the foreground app,
    /// so a test tapped here only proves scheduling if they actually go home.
    func sendTest(delay: TimeInterval = 6) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let status = NotificationPermissionState.Status(settings.authorizationStatus)
        if !status.isDeliverable {
            testState = "未发送：系统通知状态为「\(status.title)」。应用内横幅不受影响，可先到系统设置允许通知。"
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Minis 通知测试"
        content.body = "如果你在桌面看到了这条通知并听到声音，系统通知链路正常。"
        content.sound = UNNotificationSound(named: UNNotificationSoundName(rawValue: "minis-notification.wav"))
        content.userInfo = ["minisDiagnosticTest": true]
        let request = UNNotificationRequest(identifier: "minis-diagnostic-test-" + UUID().uuidString,
                                            content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false))
        do {
            try await center.add(request)
            testState = "已安排 \(Int(delay)) 秒后发送。请立刻退到桌面等待，不要停留在 Minis。"
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64((delay + 2) * 1_000_000_000))
                await collect()
            }
        } catch {
            testState = "发送失败：\(error.localizedDescription)"
        }
    }

    private func describe(_ setting: UNNotificationSetting) -> String {
        switch setting {
        case .enabled: return "开"
        case .disabled: return "关"
        case .notSupported: return "不支持"
        @unknown default: return "未知"
        }
    }
}

struct NotificationDiagnosticsView: View {
    @StateObject private var model = NotificationDiagnosticsModel()
    private let deliveredLimit = 20
    private var deliveredTitle: String {
        let count = model.snapshot.delivered.count
        return count > deliveredLimit ? "已投递（最近 \(deliveredLimit) 条，共 \(count) 条）" : "已投递（\(count)）"
    }
    @State private var copied = false

    var body: some View {
        List {
            Section("授权与开关") {
                MinisLabeledContent("授权状态", value: model.snapshot.authorization)
                MinisLabeledContent("提醒", value: model.snapshot.alert)
                MinisLabeledContent("声音", value: model.snapshot.sound)
                MinisLabeledContent("角标", value: model.snapshot.badge)
                MinisLabeledContent("锁屏", value: model.snapshot.lockScreen)
                MinisLabeledContent("通知中心", value: model.snapshot.notificationCenter)
                MinisLabeledContent("应用内音效", value: model.snapshot.cueEnabled ? "开" : "关")
                if let error = model.snapshot.lastError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }

            Section {
                Button {
                    Task { await model.sendTest() }
                } label: {
                    Label("发送测试通知（6 秒后）", systemImage: "bell.badge")
                }
                if let state = model.testState {
                    Text(state).font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("点击后请立即退到桌面。iOS 不会在前台应用上显示通知横幅，因此停留在此页看不到测试结果。")
            }

            Section("待投递（\(model.snapshot.pending.count)）") {
                if model.snapshot.pending.isEmpty { Text("无").foregroundStyle(.secondary) }
                ForEach(model.snapshot.pending, id: \.self) { Text($0).font(.caption) }
            }
            Section(deliveredTitle) {
                if model.snapshot.delivered.isEmpty { Text("无").foregroundStyle(.secondary) }
                ForEach(model.snapshot.delivered.prefix(deliveredLimit), id: \.self) { Text($0).font(.caption) }
            }

            Section {
                if let report = model.report {
                    Button {
                        UIPasteboard.general.string = report.text
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    } label: { Label(copied ? "已复制" : "复制诊断报告", systemImage: "doc.on.doc") }
                    if let url = report.writeFile() {
                        MinisShareLink(item: url) { Label("导出诊断文件", systemImage: "square.and.arrow.up") }
                    }
                }
                Button { Task { await model.collect() } } label: {
                    Label("重新读取", systemImage: "arrow.clockwise")
                }
            }
        }
        .navigationTitle("系统通知诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.collect() }
    }
}

// MARK: - Native engine (Minis ↔ Apelin) diagnostics

@MainActor
final class NativeEngineDiagnosticsModel: ObservableObject {
    struct Reply {
        var ok: Bool
        var text: String
    }
    @Published var hello: Reply?
    @Published var toolchain: Reply?
    @Published var report: MinisDiagnosticReport?
    @Published var isCollecting = false

    func collect() async {
        guard !isCollecting else { return }
        isCollecting = true
        defer { isCollecting = false }
        hello = nil
        toolchain = nil
        hello = await probe(operation: "hello")
        guard !Task.isCancelled else { return }
        if hello?.ok == true { toolchain = await probe(operation: "toolchainStatus") }
        guard !Task.isCancelled else { return }

        var r = MinisDiagnosticReport(title: "原生引擎")
        r.lines.append("— 服务连接 —")
        r.lines.append("hello：\(hello?.ok == true ? "成功" : "失败")")
        if let hello { r.lines.append(hello.text) }
        r.lines.append("")
        r.lines.append("— 工具链 —")
        if let toolchain {
            r.lines.append("toolchainStatus：\(toolchain.ok ? "成功" : "失败")")
            r.lines.append(toolchain.text)
        } else {
            r.lines.append("toolchainStatus：跳过（hello 未通过）")
        }
        r.lines.append("")
        r.lines.append("— 客户端 XPC 握手（近期，UTC）—")
        let events = await DaemonClient.shared.handshakeSnapshot()
        r.lines.append(contentsOf: events.isEmpty ? ["无新握手记录"] : events)
        r.lines.append("客户端 pid=\(getpid()) euid=\(geteuid())")
        if let exe = Bundle.main.executablePath {
            var metadata = stat()
            let described: String
            if stat(exe, &metadata) == 0 {
                described = "uid=\(metadata.st_uid) gid=\(metadata.st_gid) mode=\(String(metadata.st_mode & 0o777, radix: 8))"
            } else {
                described = "stat 失败 errno=\(errno)"
            }
            r.lines.append("主程序：\(exe) \(described)")
        } else {
            r.lines.append("主程序：路径未知")
        }
        r.lines.append("— 自启动尝试 —")
        r.lines.append(contentsOf: NativeEngineBootstrap.diagnosticSummary.components(separatedBy: "\n"))
        let candidates = NativeEngineBootstrap.daemonCandidates()
        r.lines.append("候选 daemon 路径（共 \(candidates.count) 个）：")
        r.lines.append(contentsOf: candidates.prefix(6).map { path in
            let exists = FileManager.default.isExecutableFile(atPath: path)
            return "  · \(path) [\(exists ? "可执行" : "不存在/不可执行")]"
        })
        r.lines.append("")
        r.lines.append("— 最近原生引擎日志 —")
        let lines = recentLogLines(matching: ["apelind", "Apelin", "backendUnavailable", "transportDisconnected", "MinisDev", "原生引擎"])
        r.lines.append(contentsOf: lines.isEmpty ? ["最近日志中没有原生引擎记录。"] : lines)
        r.json = ["helloOK": hello?.ok == true, "toolchainAttempted": toolchain != nil, "toolchainOK": toolchain?.ok == true]
        report = r
    }

    /// Two 10s connection rounds for hello; no second recovery for the worker check.
    private func probe(operation: String) async -> Reply {
        let seconds: UInt64 = operation == "hello" ? 25 : 15
        return await withTaskGroup(of: Reply.self) { group in
            group.addTask {
                do {
                    let value: [String: Any]
                    if operation == "hello" {
                        value = try await DevelopmentAPI.sendRaw(operation: operation, payload: [:])
                    } else {
                        value = try await DevelopmentAPI.sendRawOnce(operation: operation, payload: [:], inputURL: nil)
                    }
                    let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
                    return Reply(ok: true, text: String(data: data, encoding: .utf8) ?? "\(value)")
                } catch {
                    return Reply(ok: false, text: error.localizedDescription)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                return Reply(ok: false, text: "\(operation)：\(seconds) 秒内未完成诊断")
            }
            let first = await group.next() ?? Reply(ok: false, text: "无回复")
            group.cancelAll()
            return first
        }
    }
}

struct NativeEngineDiagnosticsView: View {
    @StateObject private var model = NativeEngineDiagnosticsModel()
    @State private var copied = false

    var body: some View {
        List {
            Section("原生引擎连接") {
                if model.isCollecting {
                    HStack(spacing: 10) { ProgressView(); Text("正在询问 apelind…") }
                }
                if let hello = model.hello {
                    MinisLabeledContent("hello", value: hello.ok ? "成功" : "失败")
                    Text(hello.text).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(hello.ok ? Color.secondary : Color.red)
                }
                if let toolchain = model.toolchain {
                    MinisLabeledContent("toolchainStatus", value: toolchain.ok ? "成功" : "失败")
                    Text(toolchain.text).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(toolchain.ok ? Color.secondary : Color.red)
                }
            }
            Section {
                Button { Task { await model.collect() } } label: {
                    Label("重新诊断", systemImage: "arrow.clockwise")
                }
                if let report = model.report {
                    Button {
                        UIPasteboard.general.string = report.text
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    } label: { Label(copied ? "已复制" : "复制诊断报告", systemImage: "doc.on.doc") }
                    if let url = report.writeFile() {
                        MinisShareLink(item: url) { Label("导出诊断文件", systemImage: "square.and.arrow.up") }
                    }
                }
            } footer: {
                Text("只显示原生服务真实返回的结果。连接失败会保留原始错误码与原因，不会显示为“未登录模型”。")
            }
        }
        .navigationTitle("Minis 与 Ape 原生引擎诊断")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.collect() }
    }
}

// MARK: - One-tap self check

@MainActor
final class SelfCheckRunner: ObservableObject {
    enum State: String {
        case pending, running, passed, warning, failed, skipped
        var title: String {
            switch self {
            case .pending: return "等待"
            case .running: return "进行中"
            case .passed: return "通过"
            case .warning: return "注意"
            case .failed: return "失败"
            case .skipped: return "未完成"
            }
        }
        var symbol: String {
            switch self {
            case .pending: return "circle.dashed"
            case .running: return "arrow.triangle.2.circlepath"
            case .passed: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.circle.fill"
            case .failed: return "xmark.circle.fill"
            case .skipped: return "minus.circle"
            }
        }
        var color: Color {
            switch self {
            case .pending: return .gray
            case .running: return .blue
            case .passed: return .green
            case .warning: return .orange
            case .failed: return .red
            case .skipped: return .secondary
            }
        }
    }

    struct Item: Identifiable {
        let id = UUID()
        let title: String
        var state: State = .pending
        var detail: String = "等待开始"
        var seconds: Double = 0
        var permission: String?
    }

    @Published private(set) var items: [Item] = SelfCheckRunner.makeItems()
    @Published private(set) var isRunning = false
    @Published private(set) var isPaused = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var budget: Double = 180
    @Published private(set) var finished = false
    @Published var report: MinisDiagnosticReport?

    private var task: Task<Void, Never>?
    private var startDate = Date()
    private var pausedAt: Date?

    static func makeItems() -> [Item] {
        [
            Item(title: "应用与存储"),
            Item(title: "内核与工作目录"),
            Item(title: "网络路径"),
            Item(title: "系统通知"),
            Item(title: "内置浏览器"),
            Item(title: "原生引擎（Ape）"),
            Item(title: "日志系统"),
            Item(title: "iCloud 身份"),
            Item(title: "通知音效资源"),
        ]
    }

    func start(budget: Double = 180) {
        guard !isRunning else { return }
        items = Self.makeItems()
        report = nil
        finished = false
        isPaused = false
        isRunning = true
        elapsed = 0
        self.budget = max(30, budget)
        startDate = Date()
        pausedAt = nil
        task = Task { @MainActor in await run() }
    }

    func pause() {
        guard isRunning, !isPaused else { return }
        isPaused = true
        pausedAt = Date()
    }

    func resume() {
        guard isRunning, isPaused else { return }
        if let pausedAt { startDate = startDate.addingTimeInterval(Date().timeIntervalSince(pausedAt)) }
        self.pausedAt = nil
        isPaused = false
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
        isPaused = false
        finished = true
        for index in items.indices where items[index].state == .running || items[index].state == .pending {
            items[index].state = .skipped
            items[index].detail = "自检已停止"
        }
        buildReport()
    }

    private func waitWhilePaused() async {
        while isPaused && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func tick() {
        elapsed = Date().timeIntervalSince(startDate)
    }

    private func run() async {
        for index in items.indices {
            if Task.isCancelled { break }
            await waitWhilePaused()
            tick()
            if elapsed > budget {
                items[index].state = .skipped
                items[index].detail = "自检时间已用完（默认 3 分钟，可手动延长）"
                continue
            }
            items[index].state = .running
            items[index].detail = "进行中…"
            let began = Date()
            let outcome = await check(index: index)
            tick()
            items[index].seconds = Date().timeIntervalSince(began)
            items[index].state = outcome.state
            items[index].detail = outcome.detail
            items[index].permission = outcome.permission
        }
        isRunning = false
        finished = true
        tick()
        buildReport()
    }

    private struct Outcome {
        var state: State
        var detail: String
        var permission: String? = nil
    }

    private func check(index: Int) async -> Outcome {
        switch index {
        case 0:
            let fm = FileManager.default
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let probe = caches.appendingPathComponent("selfcheck-\(UUID().uuidString).tmp")
            do {
                try Data("ok".utf8).write(to: probe)
                try fm.removeItem(at: probe)
                let attrs = try? fm.attributesOfFileSystem(forPath: caches.path)
                let free = (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
                return Outcome(state: .passed, detail: "缓存目录可写；可用空间 \(bytesText(free))")
            } catch {
                return Outcome(state: .failed, detail: "缓存目录不可写：\(error.localizedDescription)")
            }
        case 1:
            let fm = FileManager.default
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let minis = support.appendingPathComponent("Minis", isDirectory: true)
            try? fm.createDirectory(at: minis, withIntermediateDirectories: true)
            let writable = fm.isWritableFile(atPath: minis.path)
            return Outcome(state: writable ? .passed : .warning,
                           detail: writable ? "应用数据目录可写：\(minis.lastPathComponent)" : "应用数据目录不可写")
        case 2:
            let health = SessionConnectionHealth.shared
            return Outcome(state: health.routeAvailable ? .passed : .warning,
                           detail: health.routeAvailable ? "网络路径可用" : "当前网络路径不可用（不影响离线功能）")
        case 3:
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            let status = NotificationPermissionState.Status(settings.authorizationStatus)
            return Outcome(state: status.isDeliverable ? .passed : .warning,
                           detail: status.title + "。" + status.explanation,
                           permission: status.title)
        case 4:
            let result = await Self.checkBrowser()
            return result
        case 5:
            do {
                _ = try await DevelopmentAPI.sendRaw(operation: "hello", payload: [:])
                return Outcome(state: .passed, detail: "apelind 已响应 hello")
            } catch {
                return Outcome(state: .failed, detail: "原生引擎不可用：\(error.localizedDescription)")
            }
        case 6:
            let logger = AppLogger(category: "SelfCheck")
            logger.info("[SelfCheck] diagnostic write probe")
            let files = LoggingManager.shared.logFiles()
            return Outcome(state: files.isEmpty ? .warning : .passed,
                           detail: files.isEmpty ? "日志已写入，但还没有可读日志文件" : "日志目录可读，共 \(files.count) 个文件")
        case 7:
            let token = FileManager.default.ubiquityIdentityToken
            return Outcome(state: token == nil ? .warning : .passed,
                           detail: token == nil ? "未登录 iCloud，或本应用未启用 iCloud" : "已获取 iCloud 身份")
        case 8:
            let cues = ["build", "install", "network", "paused", "resumed", "respring", "compact", "error", "success", "confirmation", "connection", "exception", "notification"]
            let missing = cues.filter { Bundle.main.url(forResource: "minis-" + $0, withExtension: "wav") == nil }
            return Outcome(state: missing.isEmpty ? .passed : .failed,
                           detail: missing.isEmpty ? "全部 \(cues.count) 个音效资源存在" : "缺少音效：\(missing.joined(separator: ", "))")
        default:
            return Outcome(state: .skipped, detail: "无此检查项")
        }
    }

    private static func checkBrowser() async -> Outcome {
        await withCheckedContinuation { continuation in
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let webView = WKWebView(frame: .zero, configuration: config)
            let delegate = SelfCheckNavigationDelegate { result in
                continuation.resume(returning: result)
            }
            objc_setAssociatedObject(webView, &SelfCheckNavigationDelegate.key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            webView.navigationDelegate = delegate
            webView.loadHTMLString("<html><body>selfcheck</body></html>", baseURL: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                delegate.finish(.init(state: .skipped, detail: "浏览器在 12 秒内没有完成加载（可能被系统终止）"))
            }
        }
    }

    private final class SelfCheckNavigationDelegate: NSObject, WKNavigationDelegate {
        static var key: UInt8 = 0
        private let completion: (Outcome) -> Void
        private var done = false
        init(completion: @escaping (Outcome) -> Void) { self.completion = completion }
        func finish(_ outcome: Outcome) {
            guard !done else { return }
            done = true
            completion(outcome)
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finish(.init(state: .passed, detail: "WKWebView 已创建并完成一次本地加载"))
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finish(.init(state: .failed, detail: "浏览器加载失败：\(error.localizedDescription)"))
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            finish(.init(state: .failed, detail: "浏览器进程或加载失败：\(error.localizedDescription)"))
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finish(.init(state: .failed, detail: "WebContent 进程被系统终止"))
        }
    }

    private func buildReport() {
        var r = MinisDiagnosticReport(title: "一键自检")
        let passed = items.filter { $0.state == .passed }.count
        let warnings = items.filter { $0.state == .warning }.count
        let failed = items.filter { $0.state == .failed }.count
        let skipped = items.filter { $0.state == .skipped }.count
        r.lines.append("— 总览 —")
        r.lines.append("通过 \(passed) · 注意 \(warnings) · 失败 \(failed) · 未完成 \(skipped) · 用时 \(String(format: "%.1f", elapsed)) 秒 / 预算 \(Int(budget)) 秒")
        r.lines.append("")
        for item in items {
            r.lines.append("[\(item.state.title)] \(item.title)（\(String(format: "%.2f", item.seconds))s）")
            r.lines.append("  \(item.detail)")
            if let permission = item.permission { r.lines.append("  允许状态：\(permission)") }
        }
        report = r
    }
}

struct SelfCheckView: View {
    @StateObject private var runner = SelfCheckRunner()
    @State private var copied = false

    var body: some View {
        List {
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    MinisLabeledContent("已用时间", value: String(format: "%.0f 秒", runner.elapsed))
                    MinisLabeledContent("自检预算", value: "\(Int(runner.budget)) 秒")
                }
                if runner.isRunning {
                    HStack(spacing: 12) {
                        Button {
                            runner.isPaused ? runner.resume() : runner.pause()
                        } label: {
                            Label(runner.isPaused ? "继续自检" : "暂停自检", systemImage: runner.isPaused ? "play.fill" : "pause.fill")
                        }.buttonStyle(.bordered)
                        Button(role: .destructive) { runner.stop() } label: {
                            Label("结束", systemImage: "stop.fill")
                        }.buttonStyle(.bordered)
                    }
                } else {
                    Button { runner.start() } label: {
                        Label(runner.finished ? "重新自检（3 分钟）" : "开始一键自检（3 分钟）", systemImage: "checklist")
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }.buttonStyle(.borderedProminent)
                }
            } footer: {
                Text("自检在后台逐项执行，期间可以继续操作应用，不影响当前会话。默认 3 分钟；某项在预算内未完成会标记为未完成，不会伪造通过。")
            }

            Section("检查项") {
                ForEach(runner.items) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: item.state.symbol).foregroundStyle(item.state.color).frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(item.title).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(item.state.title).font(.caption).foregroundStyle(item.state.color)
                            }
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let permission = item.permission {
                                Text("允许状态：\(permission)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.vertical, 2)
                }
            }

            if let report = runner.report {
                Section("自检报告") {
                    Button {
                        UIPasteboard.general.string = report.text
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                    } label: { Label(copied ? "已复制" : "复制报告", systemImage: "doc.on.doc") }
                    if let url = report.writeFile() {
                        MinisShareLink(item: url) { Label("导出报告文件", systemImage: "square.and.arrow.up") }
                    }
                }
            }
        }
        .navigationTitle("一键自检")
        .navigationBarTitleDisplayMode(.inline)
    }
}
