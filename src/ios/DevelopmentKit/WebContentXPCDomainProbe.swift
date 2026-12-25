// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XPC

/// [T-webkit-xpc-domain] 探测 `com.apple.WebKit.WebContent` 这个 XPC 服务在**本进程的
/// launchd 域**里能不能被找到。
///
/// 依据（WebKit-7614.1.10，即 iOS 16.1）：`ProcessLauncherCocoa.mm` 用
/// `xpc_connection_create("com.apple.WebKit.WebContent", nullptr)` 拉起网页进程 ——
/// WebContent 由**调用方所在 launchd 域**的 launchd 负责 spawn。而
/// `AuxiliaryProcess::initializeSandbox` 在 iOS 上是 `RELEASE_ASSERT_NOT_REACHED()`，
/// `WebProcess::initializeSandbox` 实体只在 `PLATFORM(MAC)` 下编译 —— iOS 根本不读
/// `.sb` 文件建沙箱。所以"WebContent 19ms 就没了"只剩两种解释：
///   1. 服务名在本域查不到 → 连接立刻失效，没有进程也没有崩溃报告；
///   2. 服务能拉起，但子进程拿不到它要的容器/环境 → 起来就退。
/// 两者修法完全不同，必须分开测。这里测第 1 种。
///
/// 线程：真会向服务发一条消息，**绝不能在主线程等**（诊断报告在主线程生成，阻塞
/// 1.5 秒会冻住界面）。所以探测跑在后台队列，报告只读上一次的结论。
enum WebContentXPCDomainProbe {
    static let serviceName = "com.apple.WebKit.WebContent"

    private static let lock = NSLock()
    private static var cachedResult: String?
    private static var probeScheduled = false

    /// 最近一次的结论；还没测出来时给一句"探测中"，绝不阻塞调用方。
    static var latestResult: String {
        lock.lock()
        defer { lock.unlock() }
        if let cachedResult { return cachedResult }
        scheduleIfNeeded()
        return "探测中（下次报告可见）"
    }

    /// 只排一次：重复排会让每次失败报告都多一个后台探测。
    private static func scheduleIfNeeded() {
        if probeScheduled { return }
        probeScheduled = true
        DispatchQueue.global(qos: .utility).async {
            let result = run(timeout: 1.5)
            lock.lock()
            cachedResult = result
            lock.unlock()
        }
    }

    /// 后台执行的实际探测。
    private static func run(timeout: TimeInterval) -> String {
        guard let connection = xpc_connection_create(serviceName, nil) else {
            return "建连失败（service 名为空？）"
        }

        let done = DispatchSemaphore(value: 0)
        let resultLock = NSLock()
        var result: String?

        xpc_connection_set_event_handler(connection) { event in
            let type = xpc_get_type(event)
            guard type == XPC_TYPE_ERROR else { return }
            resultLock.lock()
            defer { resultLock.unlock() }
            guard result == nil else { return }
            if event === XPC_ERROR_CONNECTION_INVALID {
                // 专指"服务名在本域不存在/被拒"，不是子进程崩溃。
                result = "域里没有该服务（CONNECTION_INVALID）"
            } else if event === XPC_ERROR_CONNECTION_INTERRUPTED {
                result = "连接被中断（服务存在但立刻断开）"
            } else {
                result = "其它 XPC 错误（服务存在，握手阶段失败）"
            }
            done.signal()
        }
        xpc_connection_resume(connection)

        // 发一条空字典：只为了让 launchd 去解析服务名。
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_connection_send_message(connection, message)

        let waited = done.wait(timeout: .now() + timeout)
        xpc_connection_cancel(connection)

        resultLock.lock()
        defer { resultLock.unlock() }
        if let result { return result }
        return waited == .success
            ? "无结论"
            : "\(String(format: "%.1f", timeout)) 秒内无回音（服务存在，未应答探针）"
    }
}
