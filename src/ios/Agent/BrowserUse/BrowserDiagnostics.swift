import Foundation
import UIKit

/// Structured environment report attached to a -3001 termination.
///
/// The one-line version already answered one question — "is this memory?" — by
/// reporting `app available 2967 MB`. It could not answer the next one, which
/// is the one that matters: whether WebKit refused to start the WebContent
/// process or started it and lost it immediately. That distinction decides
/// which layer to fix, and it is visible from inside the app:
///
///   * if the sandbox checks below say the app cannot read outside its own
///     container, the signature is not being honoured the way the app assumes,
///     and WebKit has no business starting a content process for it;
///   * if they pass, the process was permitted and died anyway, so the cause is
///     in WebKit's own startup path.
///
/// Everything here is read from the app itself, so it costs nothing and needs
/// no syslog — which the device does not have for this failure.
enum BrowserDiagnostics {

    /// One multi-line block, grouped so a glance is enough. Values that cannot
    /// be read say so instead of being omitted: a missing line reads as "fine".
    static func terminationReport(
        attempts: Int,
        interval: TimeInterval?,
        usesMemoryStore: Bool,
        poolRotated: Bool,
        snapshot: BrowserResourceMonitor.Snapshot
    ) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let device = UIDevice.current

        var lines: [String] = []

        lines.append("【系统】iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            + " · \(device.model) · 机身温度 \(thermalText(snapshot.thermalState))"
            + " · 低电量模式 \(snapshot.lowPowerMode ? "开" : "关")")

        let intervalText = interval.map { String(format: "%.2f 秒", $0) } ?? "未知"
        lines.append("【进程】第 \(attempts) 次终止 · 距上次 \(intervalText)"
            + " · 数据存储 \(usesMemoryStore ? "仅内存" : "持久化")"
            + " · 网页进程池 \(poolRotated ? "已重建" : "未重建")")

        lines.append("【内存】本应用 \(snapshot.appMemoryMB) MB"
            + " · 还可分配 \(snapshot.appAvailableMemoryMB) MB"
            + " · CPU \(String(format: "%.0f", snapshot.appCPUPercent))%")

        // Sandbox evidence. An app that cannot read /Applications is running
        // sandboxed; the shipped entitlement says it should not be. These two
        // lines are the difference between "signature not honoured" and
        // "signature honoured, WebKit still failed".
        let applicationsReadable = FileManager.default.isReadableFile(
            atPath: "/Applications/ZengniuMinis.app/Info.plist")
        let globalPrefsReadable = FileManager.default.isReadableFile(
            atPath: "/private/var/mobile/Library/Preferences/.GlobalPreferences.plist")
        let containerWritable = isContainerWritable()
        lines.append("【沙盒】应用目录 \(applicationsReadable ? "可读" : "不可读")"
            + " · 系统偏好 \(globalPrefsReadable ? "可读" : "不可读")"
            + " · 数据容器 \(containerWritable ? "可写" : "不可写")"
            + " → \(applicationsReadable && globalPrefsReadable ? "无沙盒已生效" : "无沙盒未生效")")

        let profile = Bundle.main.bundlePath + "/embedded.mobileprovision"
        lines.append("【签名】包名 \(Bundle.main.bundleIdentifier ?? "未知")"
            + " · 描述文件 \(FileManager.default.fileExists(atPath: profile) ? "有" : "无")"
            + " · 主程序可执行 \(Bundle.main.executablePath.map { FileManager.default.isExecutableFile(atPath: $0) ? "是" : "否" } ?? "未知")")

        lines.append("【网页进程】-3001 表示网页内容进程已被终止"
            + " · 该进程内存无法通过公开接口读取")
        lines.append("【系统日志】" + recentJetsamText())

        return lines.joined(separator: "\n")
    }

    /// Whether the system recorded a memory kill for WebContent.
    ///
    /// This is the one fact the app can read that tells "the system reclaimed
    /// it" apart from "it never started": jetsam writes an .ips file, a refused
    /// start writes nothing. Only the newest few files are opened, and only
    /// their first few KB, because the reports are large and this runs on the
    /// main actor while the user is looking at an error card.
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
            // read(upToCount:) returns Data? and throws, so `try?` yields Data??.
            guard let maybeHead = try? handle.read(upToCount: 8192),
                  let head = maybeHead,
                  let text = String(data: head, encoding: .utf8) else { continue }
            if text.contains("WebContent") { withWebContent += 1 }
        }
        return "最近 \(jetsam.count) 份内存回收记录，其中 \(withWebContent) 份涉及网页进程"
    }

    /// `ProcessInfo.thermalState` is a plain string here; the UI is Chinese.
    private static func thermalText(_ state: String) -> String {
        switch state.lowercased() {
        case "nominal": return "正常"
        case "fair": return "偏热"
        case "serious": return "较热"
        case "critical": return "过热"
        default: return state
        }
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
