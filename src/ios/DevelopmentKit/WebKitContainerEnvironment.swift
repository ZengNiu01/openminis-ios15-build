// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// [T-webkit-real-home] 创建/加载网页时，把 WebContent 会读到的容器环境换成真实路径。
///
/// 依据（WebKit-7614.1.10，即 iOS 16.1 的 Safari 16.1）：
///
/// - `Source/WebKit/UIProcess/Launcher/cocoa/ProcessLauncherCocoa.mm` 的
///   `PLATFORM(IOS_FAMILY)` 分支，在向 launchd 发 bootstrap 消息前会把本进程的
///   `HOME`、`CFFIXED_USER_HOME`、`TMPDIR` 显式塞进 `ContainerEnvironmentVariables`
///   （源码注释：Clients that set these environment variables explicitly do not have
///   the values automatically forwarded by libxpc）。**WebContent 的这三个值由宿主传给它。**
/// - `AuxiliaryProcess::initializeSandbox` 在 iOS 上是 `RELEASE_ASSERT_NOT_REACHED()`
///   （`AuxiliaryProcessIOS.mm`），`WebProcess::initializeSandbox` 的实体只在
///   `PLATFORM(MAC)` 下编译。所以 iOS 的 WebContent 沙盒**不是 WebKit 读 `.sb` 建的**，
///   而是 launchd spawn 这个 XPC service 时施加的 —— "给 WebKit 补 .sb" 这条路
///   在 iOS 上根本不成立（1.15.63–1.15.66 一直在补，这是白做的）。
///
/// 于是只剩两种可能，必须分开验证，不能混为一谈：
///   1. **这三个变量在 jbroot 下指向 `.jbroot-` 里的路径**，WebContent 在真实容器里
///      够不到，起来就退（本文件处理这一种）；
///   2. `com.apple.WebKit.WebContent` 在宿主所在 launchd 域里**根本查不到**，
///      连接立刻失效 —— 那连进程都不会有（由 `WebContentXPCDomainProbe` 判定）。
///
/// 现状：诊断里"数据容器=可写"说明 uicache 已给本 app 一个真实数据容器，`HOME`
/// 很可能本来就是真的。所以本文件在多数情况下是 no-op —— 保留它是零风险的下限
/// 保护，真正的判据是那个 XPC 域探针。**不要把这里的注释当成已证实的结论。**
///
/// 处理办法：只有在变量确实带 roothide 根时才替换，创建/加载完成后无条件还原。
enum WebKitContainerEnvironment {
    /// WebKit 会转发给 WebContent 的三个键。
    static let forwardedKeys = ["HOME", "CFFIXED_USER_HOME", "TMPDIR"]

    private static let lock = NSLock()

    /// 去掉路径里的 roothide 根。不含根名时返回 nil（说明本来就是真实路径）。
    /// 路径按字面读：`realpath` 会解析到 rootless 的另一侧，反而丢掉要找的名字。
    static func realPath(for path: String) -> String? {
        guard let root = RoothideRoot.containing(path) else { return nil }
        let stripped = path.dropFirst(root.count)
        return stripped.isEmpty ? "/" : String(stripped)
    }

    /// 三个变量当前是否指向 jbroot。诊断用，不读出具体值。
    static var redirectedKeys: [String] {
        forwardedKeys.filter { key in
            guard let raw = getenv(key), let value = String(validatingUTF8: raw) else { return false }
            return realPath(for: value) != nil
        }
    }

    /// [T-webkit-real-home] 上一次创建/加载窗口里实际替换了哪些键。
    ///
    /// 诊断原来只报 `redirectedKeys`，也就是**报告生成那一刻**的环境 —— 而那一刻
    /// 早已还原，所以它永远说"被重定向"，看不出窗口内到底有没有生效。1.15.68 的
    /// 报告就是这样：明明包住了创建和加载，诊断仍显示 `容器环境=被重定向`。
    /// 这里记录窗口内真实发生的事，报告改读它。
    private static var lastApplied: [String] = []

    static var lastAppliedKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lastApplied
    }

    /// 在 `body` 执行期间把需要改的变量指向真实路径，结束后无条件还原。
    ///
    /// 还原必须无条件执行：即使 `body` 抛错，也不能把 app 自己留在别人的 HOME 上。
    /// 一个都不需要改时（TrollStore 版，或 uicache 已给真实容器）不进临界区。
    static func withRealContainerEnvironment<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }

        var saved: [(String, String)] = []
        for key in forwardedKeys {
            guard let raw = getenv(key), let value = String(validatingUTF8: raw),
                  let real = realPath(for: value)
            else { continue }
            saved.append((key, value))
            setenv(key, real, 1)
        }
        lastApplied = saved.map(\.0)
        guard !saved.isEmpty else { return body() }
        defer {
            for (key, value) in saved {
                setenv(key, value, 1)
            }
        }
        return body()
    }
}
