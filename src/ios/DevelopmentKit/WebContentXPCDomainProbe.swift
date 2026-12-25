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

    private static func run(timeout: TimeInterval) -> String {
        guard let connection = serviceName.withCString({ app_xpc_connection_create($0) }) else {
            return "建连失败（返回空连接）"
        }

        let done = DispatchSemaphore(value: 0)
        let resultLock = NSLock()
        var result: String?

        xpc_connection_set_event_handler(connection) { event in
            guard xpc_get_type(event) == AppXPC.typeError else { return }
            resultLock.lock()
            defer { resultLock.unlock() }
            guard result == nil else { return }
            // xpc_copy_description 是函数，取到的是 "Connection invalid" /
            // "Connection interrupted" 这类原文，足够区分两种成因。
            var description = "无法描述"
            if let text = xpc_copy_description(event) {
                description = String(cString: text)
                free(UnsafeMutableRawPointer(text))
            }
            if description.contains("invalid") {
                result = "域里没有该服务（\(description)）"
            } else if description.contains("interrupt") {
                result = "连接被中断（服务存在但立刻断开：\(description)）"
            } else {
                result = "其它 XPC 错误（服务存在，握手阶段失败：\(description)）"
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
