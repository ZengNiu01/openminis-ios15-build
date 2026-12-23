// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin

/// [T-webkit-clean-env] 让 WebContent 子进程不再继承越狱注入环境。
///
/// roothide 用 `DYLD_INSERT_LIBRARIES`（以及 XPC 的 `__XPC_` 变体）把注入库塞进
/// 每一个进程。宿主进程里的 WebKit 派生子进程时，这些变量会被 `xpcproxy` /
/// `posix_spawn` 原样带过去，WebContent 在真沙箱里加载 jbroot 下的 dylib必然失败，
/// 于是启动 19 毫秒就退出 —— 表现就是"浏览器白页 / 一打开就终止"。
///
/// iOS 15.1 上同一份 deb 正常，是因为那一代的注入与派生环境不同；iOS 16 把
/// WebContent 的派生环境收得更紧，这个问题才暴露出来。
///
/// 清变量对本进程没有影响：注入库在进程启动时就已经加载完，`unsetenv` 只改变
/// 之后 spawn 的子进程要继承的环境。TrollStore 安装本来就没有这层注入，调用
/// 这里等同于 no-op。
enum WebKitEnvironmentSanitizer {
    /// 会被子进程继承、且指向越狱根的 dyld 变量。`__XPC_` 是 xpcproxy 的入口形式。
    static let injectedKeys = [
        "DYLD_INSERT_LIBRARIES",
        "__XPC_DYLD_INSERT_LIBRARIES",
        "DYLD_LIBRARY_PATH",
        "__XPC_DYLD_LIBRARY_PATH",
        "DYLD_FRAMEWORK_PATH",
        "__XPC_DYLD_FRAMEWORK_PATH",
        "DYLD_FALLBACK_LIBRARY_PATH",
        "DYLD_FALLBACK_FRAMEWORK_PATH",
    ]

    /// 当前进程是否还带着注入变量（只看有没有，不读出值）。
    static var hasInjectedEnvironment: Bool {
        injectedKeys.contains { getenv($0) != nil }
    }

    /// 启动时是否带着注入变量（只记第一次，之后清理掉也能说清"本来有没有"）。
    private(set) static var hadInjectionAtLaunch: Bool?

    /// 只有 jbroot（deb 安装）才需要这层清理：TrollStore 版没有越狱注入，
    /// 动它的环境只会带来风险，所以直接不碰。
    static var isJailbreakHost: Bool {
        Bundle.main.bundlePath.contains(".jbroot-")
    }

    /// 清掉注入变量。返回是否真的动过。
    @discardableResult
    static func apply() -> Bool {
        if hadInjectionAtLaunch == nil {
            hadInjectionAtLaunch = isJailbreakHost && hasInjectedEnvironment
        }
        guard isJailbreakHost else { return false }
        var changed = false
        for key in injectedKeys where getenv(key) != nil {
            unsetenv(key)
            changed = true
        }
        return changed
    }
}