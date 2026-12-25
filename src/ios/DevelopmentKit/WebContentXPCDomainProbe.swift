// SPDX-License-Identifier: GPL-3.0-or-later
import CAppXPC
import Foundation
@preconcurrency import XPC

/// [T-webkit-xpc-domain] 探测 `com.apple.WebKit.WebContent` 这个 XPC 服务在**本进程的
/// launchd 域**里能不能被找到。
///
/// 为什么值得单独测一次（WebKit-7614.1.10，即 iOS 16.1 的源码）：
/// - `ProcessLauncherCocoa.mm` 用 `xpc_connection_create("com.apple.WebKit.WebContent")`
///   拉起网页进程 —— WebContent 由**调用方所在 launchd 域**的 launchd 负责 spawn。
/// - `AuxiliaryProcess::initializeSandbox` 在 iOS 上是 `RELEASE_ASSERT_NOT_REACHED()`，
///   `WebProcess::initializeSandbox` 的实体只在 `PLATFORM(MAC)` 下编译 —— iOS 的
///   WebContent 沙盒**不是 WebKit 读 `.sb` 建**的。所以"补 .sb"在 iOS 上不成立。
///
/// 于是 19ms 退出只剩两种解释，修法完全不同，必须分开测：
///   1. 服务名在本域查不到 → 连接立刻失效，没有进程也没有崩溃报告；
///   2. 服务能拉起，但子进程拿不到它要的环境 → 起来就退。
/// 本探针测第 1 种：建连、发一条空消息、看回调来的是不是连接失效。
///
/// 约束（都是踩过的坑）：
/// - 不在 Swift 里直呼 SDK 的 XPC 类型/错误宏：那些名字在 Swift 里会解析到
///   libswiftXPC.dylib 导出的访问器，把该库从弱链接变成必需，iOS 15 在 main 之前
///   就被 dyld 打死（模块注释里写明了这件事，`make check` 也会拦）。这里全部通过
///   `CAppXPC` shim 与函数取值（`AppXPC.typeError`、`app_xpc_connection_create`、
///   `xpc_copy_description`）。
/// - 不在主线程等：诊断报告在主线程生成，阻塞 1.5 秒会冻界面。探测跑后台队列，
///   报告只读缓存结论。
enum WebContentXPCDomainProbe {
    static let serviceName = "com.apple.WebKit.WebContent"

    /// 探针结论的机器可读形式。诊断只需要文字，但**行为**要看这个：
    /// 「本域根本没有这个服务」时，重建多少次都不会有 WebContent，应当直接
    /// 告诉用户，而不是走两轮自动恢复、白烧 CPU 和热量。
    enum Verdict: Equatable {
        case unknown        // 还没测出来
        case serviceAbsent  // 连接失效：本域查不到这个服务
        case interrupted    // 服务能拉起但立刻断开
        case other          // 服务存在，握手阶段失败 / 无回音
    }

    private static let lock = NSLock()
    private static var cachedResult: String?
    private static var cachedVerdict: Verdict = .unknown
    private static var probeScheduled = false

    /// 最近一次的结论；还没测出来时给一句"探测中"，绝不阻塞调用方。
    static var latestResult: String {
        lock.lock()
        defer { lock.unlock() }
        if let cachedResult { return cachedResult }
        scheduleIfNeeded()
        return "探测中（下次报告可见）"
    }

    /// 机器可读的结论。没测出来时返回 `.unknown`（调用方按老行为走）。
    static var latestVerdict: Verdict {
        lock.lock()
        defer { lock.unlock() }
        scheduleIfNeeded()
        return cachedVerdict
    }

    /// 只排一次：重复排会让每次失败报告都多一个后台探测。
    private static func scheduleIfNeeded() {
        if probeScheduled { return }
        probeScheduled = true
        DispatchQueue.global(qos: .utility).async {
            let (result, verdict) = run(timeout: 1.5)
            lock.lock()
            cachedResult = result
            cachedVerdict = verdict
            lock.unlock()
        }
    }

    /// 后台线程等待回调时用来交接结论的小盒子。
    /// 用类而不是捕获可变局部变量：闭包在别的队列上跑，捕获 `var` 在 Swift 6
    /// 语言模式下会报并发错误（Swift 5 模式下也报警告）。
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: (String, Verdict)?
        func claim(_ result: (String, Verdict)) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard stored == nil else { return false }
            stored = result
            return true
        }
        var value: (String, Verdict)? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    /// 提前开跑：WebView 74ms 就死的时候，终止回调里再开始探测就来不及了。
    /// 应用启动时调一次，等用户真正打开浏览器时结论已经缓存好。
    static func warmUp() {
        lock.lock()
        scheduleIfNeeded()
        lock.unlock()
    }

    private static func run(timeout: TimeInterval) -> (String, Verdict) {
        guard let connection = serviceName.withCString({ app_xpc_connection_create($0) }) else {
            return ("建连失败（返回空连接）", .other)
        }

        let done = DispatchSemaphore(value: 0)
        let outcome = Outcome()

        xpc_connection_set_event_handler(connection) { event in
            guard xpc_get_type(event) == AppXPC.typeError else { return }
            // 用 XPC 官方错误常量判断种类，不解析本地化描述文本：
            // `xpc_copy_description` 在中文系统上给的不是 "Connection invalid"，
            // 按 `contains("invalid")` 判断会直接判错。
            let kind = app_xpc_error_kind(event)
            var buffer = [CChar](repeating: 0, count: 256)
            let detail = app_xpc_describe(event, &buffer, buffer.count)
                ? String(cString: buffer)
                : "无可读描述"
            let verdict: (String, Verdict)
            switch kind {
            case 0: verdict = ("域里没有该服务（\(detail)）", .serviceAbsent)
            case 1: verdict = ("连接被中断（服务存在但立刻断开：\(detail)）", .interrupted)
            default: verdict = ("其它 XPC 错误（服务存在，握手阶段失败：\(detail)）", .other)
            }
            guard outcome.claim(verdict) else { return }
            done.signal()
        }
        // 用 resume 而不是 activate：resume 从 iOS 5 就有，activate 的可用性
        // 下限更晚；这里只是发一条探针消息，不需要新 API 的语义。
        xpc_connection_resume(connection)

        // 发一条空字典：只为了让 launchd 去解析服务名。
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_connection_send_message(connection, message)

        let waited = done.wait(timeout: .now() + timeout)
        xpc_connection_cancel(connection)

        if let verdict = outcome.value { return verdict }
        return (waited == .success
                ? "无结论"
                : "\(String(format: "%.1f", timeout)) 秒内无回音（服务存在，未应答探针）", .other)
    }
}
