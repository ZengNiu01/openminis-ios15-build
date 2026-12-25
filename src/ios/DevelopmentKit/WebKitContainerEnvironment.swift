// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// [T-webkit-real-home] 把 WebContent 看到的容器环境换回真实路径。
///
/// 依据（WebKit-7614.1.10，即 iOS 16.1 的 Safari 16.1）：
///
/// - `Source/WebKit/UIProcess/Launcher/cocoa/ProcessLauncherCocoa.mm` 的
///   `PLATFORM(IOS_FAMILY)` 分支在向 launchd 发 bootstrap 消息前，会把当前进程的
///   `HOME`、`CFFIXED_USER_HOME`、`TMPDIR` 显式塞进
///   `ContainerEnvironmentVariables`（注释原文：Clients that set these environment
///   variables explicitly do not have the values automatically forwarded by libxpc）。
///   也就是说：**WebContent 的这三个值，是宿主 app 传给它的**。
/// - `AuxiliaryProcess::initializeSandbox` 在 iOS 上是
///   `RELEASE_ASSERT_NOT_REACHED()`（`AuxiliaryProcessIOS.mm`），
///   `WebProcess::initializeSandbox` 的实体只在 `PLATFORM(MAC)` 下编译。
///   所以 iOS 的 WebContent 沙盒不是 WebKit 读 `.sb` 文件建的，而是 launchd 在
///   spawn 这个 XPC service 时施加的。这条路走不到"给 WebKit 补 .sb"上去。
///
/// 于是在 roothide（deb 安装）下就出现了这个局面：app 跑在 `.jbroot-xxxx` 里，
/// 它的 `HOME` / `CFFIXED_USER_HOME` 指向 jbroot 内的 `/var/mobile`；WebKit 原样
/// 把这三个路径交给 WebContent，而 WebContent 处在**真实的**沙盒与容器里，那些
/// `.jbroot-` 路径在它的视野里既不存在也无权访问。进程在 19 毫秒内退出，崩溃报告
/// 落在 JavaScriptCore 的 Gigacage 初始化上（1.15.45 抓到过 JSC Gigacage /
/// PAC_EXCEPTION）——它是在容器里建自己的运行目录时就失败，而不是页面脚本出错。
///
/// 同一份二进制经 TrollStore 安装（真实容器）时浏览器正常，正是因为它的 HOME 本来
/// 就是真的。这也解释了为什么补 `.sb`、清 DYLD、加私有权益都没有效果。
///
/// 处理办法：创建 `WKWebView` 的那一瞬间，把这三个变量换成去掉 roothide 根的真实
/// 路径，创建完立刻还原。WebKit 只在 `launchProcess` 里读一次，读到的就是真实路径。
/// 用锁包住，避免多个标签页并发创建时互相踩。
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
        forwardedKeys.filter { getenv($0).flatMap { String(validatingUTF8: $0) }.map(realPath(for:) != nil) ?? false }
    }

    /// 在 `body` 执行期间把三个变量指向真实路径，结束后还原。
    ///
    /// 还原必须无条件执行：即使 `body` 抛错，也不能把 app 自己留在别人的 HOME 上。
    /// 只在有变量需要改时才加锁，TrollStore 版（没有 jbroot）不进临界区。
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
        defer {
            for (key, value) in saved {
                setenv(key, value, 1)
            }
        }
        return body()
    }
}
