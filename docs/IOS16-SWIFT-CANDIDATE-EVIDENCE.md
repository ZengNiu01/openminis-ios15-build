# iOS 16.1.1 / Dopamine rootless 的原生 Swift 编译器证据

结论：**Procursus 确实公开分发 rootless 原生 iOS Swift 5.9.2 和 5.7.2 编译器包，并非只有运行库。Swift 5.9.2 是本场景优先核验的候选，但未找到或执行 iPhone 13 Pro Max / A15 / iOS 16.1.1 / Dopamine + SDK 17.2 的完整实测，不能宣称这组配置已验证可用。** 本次仅查阅公开元数据、软件源索引、文件清单和源码；没有下载或执行编译器二进制、安装软件或修改项目。

## Procursus 可核验发行包

官方 rootless Packages 索引：
https://apt.procurs.us/dists/iphoneos-arm64-rootless/1800/main/binary-iphoneos-arm64/Packages

官方文件清单：
https://apt.procurs.us/dists/iphoneos-arm64-rootless/1800/main/Contents-iphoneos-arm64

发行元数据：
https://apt.procurs.us/dists/iphoneos-arm64-rootless/1800/Release

索引中的两个实际编译器包如下；架构字段均为 `iphoneos-arm64`，路径明确属于 `iphoneos-arm64-rootless/1800`，描述均为 `Swift developer package`。

| 包 | 版本 | 下载大小（字节） | 依赖 |
|---|---|---:|---|
| `swift-5.9.2` | `5.9.2~RELEASE` | 422018926 | `libiosexec1 (>= 1.3.1), libllvm16, ld64 (>= 609-3), build-essential` |
| `swift-5.7.2` | `5.7.2~RELEASE` | 172187734 | `libiosexec1 (>= 1.2.2), libllvm14, ld64 (>= 609-3), build-essential` |

5.9.2 完整包地址：
https://apt.procurs.us/pool/main/iphoneos-arm64-rootless/1800/llvm/swift-5.9.2_5.9.2~RELEASE_iphoneos-arm64.deb

SHA-256：`4f176652e9e61ab1d3b76d18efbf7c2d397c944eb8a3b4ffcbe7fde1d229643a`

5.7.2 完整包地址：
https://apt.procurs.us/pool/main/iphoneos-arm64-rootless/1800/llvm/swift-5.7.2_5.7.2~RELEASE_iphoneos-arm64.deb

SHA-256：`7a5a8e0303bc06943321bc62a60797b9e3309caec524dfe1a38742975fcbacd9`

以上大小和哈希是 Packages 索引声明，未下载包进行独立验算。索引同时列出两个版本的 `swift` 元包，分别依赖对应版本包；5.9.2 元包大小只有 6376 字节。应区分 `swift` 元包与真正承载编译器的 `swift-5.9.2`。

Contents 直接列出：

```text
/var/jb/usr/bin/swiftc                         swift
/var/jb/usr/bin/swiftc-5.9.2                   swift-5.9.2
/var/jb/usr/lib/llvm-16/bin/swiftc             swift-5.9.2
/var/jb/usr/lib/llvm-16/bin/swift-frontend     swift-5.9.2
/var/jb/usr/bin/swiftc-5.7.2                   swift-5.7.2
/var/jb/usr/lib/llvm-14/bin/swift-frontend     swift-5.7.2
```

这证明包内容包含驱动和编译前端。**前端的 arm64/iOS 宿主证据来自包架构及构建配方；没有读取其 Mach-O 头、加载命令或实际 dyld 导入，不能把这些证据表述成二进制审计或设备执行验证。**

## 原生宿主和最低版本的证据边界

Swift 5.9.2 更新提交：
https://github.com/ProcursusTeam/Procursus/commit/03bf1e3d9653f07faca80f874b2be58b07f6eab6

该提交的固定 Makefile：
https://github.com/ProcursusTeam/Procursus/blob/03bf1e3d9653f07faca80f874b2be58b07f6eab6/Makefile

实际读到：`1800 <= CFVER < 1900` 分支设置 `IPHONEOS_DEPLOYMENT_TARGET := 15.0`；rootless 分支设置 `MEMO_ARCH := arm64`、`PLATFORM := iphoneos`、`DEB_ARCH := iphoneos-arm64`、`LLVM_TARGET := arm64-apple-ios$(IPHONEOS_DEPLOYMENT_TARGET)`、`MEMO_PREFIX ?= /var/jb`、`MEMO_SUB_PREFIX ?= /usr`。

Swift 构建配方：
https://github.com/ProcursusTeam/Procursus/blob/main/makefiles/llvm.mk

本次查阅 main 对应提交为 `b6185221bf1ce3dda8b4baeee61e75e3f7c7d399`，固定链接：
https://github.com/ProcursusTeam/Procursus/blob/b6185221bf1ce3dda8b4baeee61e75e3f7c7d399/makefiles/llvm.mk

配方设置 `SWIFT_VERSION := 5.9.2`；对 `iphoneos` 选择 `SWIFT_VARIANT=IOS`，设置 `SWIFT_HOST_VARIANT=$(PLATFORM)`、`SWIFT_HOST_VARIANT_ARCH=$(MEMO_ARCH)`、`SWIFT_HOST_VARIANT_SDK=${SWIFT_VARIANT}`，把 `swiftc` 和 `swift-frontend` 打进版本包，并签名。这是**交叉构建出在 iOS 上运行的编译器**，不是让用户在 Mac/Linux 上运行的交叉编译器。

可报告的宿主下限是“源码声明的 iOS 15.0 部署基线”，不能据此保证所有发行二进制和强依赖在 iOS 16.1.1 可加载；更不能仅凭 deb firmware 字段下结论。本次没有确认最老实测宿主，也没有确认目标 A15 设备的完整导入符号、依赖、签名与执行结果。

## SDK 17.2、UIKit/SwiftUI 与运行库限制

SDK 17.2 的公开 SwiftUI arm64 文本接口：
https://github.com/xybp888/iOS-SDKs/blob/master/iPhoneOS17.2.sdk/System/Library/Frameworks/SwiftUI.framework/Modules/SwiftUI.swiftmodule/arm64-apple-ios.swiftinterface

已读到文件头：

```text
// swift-interface-format-version: 1.0
// swift-compiler-version: Apple Swift version 5.9.2 (swiftlang-5.9.2.2.11 clang-1500.1.0.2.2)
// swift-module-flags: -target arm64-apple-ios17.2 -enable-objc-interop -enable-library-evolution -swift-version 5 ... -module-name SwiftUI
```

这为优先选择 Procursus 5.9.2 提供版本匹配依据，**不等于上游 Swift 5.9.2 与 Apple swiftlang 5.9.2 完全一致，也不是 UIKit/SwiftUI 导入、链接或运行成功的证据**。5.7.2 虽是真编译器，不能据包存在就宣称它可读 SDK 17.2 全部 Swift 接口；本次没有验证该搭配。

配方明确 `SWIFT_BUILD_DYNAMIC_STDLIB=FALSE`、`SWIFT_STDLIB_SUPPORT_BACK_DEPLOYMENT=TRUE`。Contents 有 `libswiftCompatibility50.a`、`51.a`、`56.a`、`Concurrency.a`、`DynamicReplacements.a`、`Packs.a` 等兼容归档；未见版本包提供 `libswiftCore.dylib` 或 `libswift_Concurrency.dylib`。因此不能声称装这个包就升级了设备 Swift 系统运行时。SDK 中 `.tbd` 是链接存根，不提供设备运行时实现；UIKit/SwiftUI 仍依赖设备框架。用 SDK 17.2 面向 iOS 16.1.1 构建，应明确 deployment target，并对 iOS 17 API 做可用性处理。

**Swift 5.9.2 也不能被登记成 Swift 5.10/6.1。** 若项目、依赖、宏插件或构建脚本确实要求 5.10/6.1 的语法、模块格式或编译器能力，找到 5.9.2 不能消除这些阻塞。仅有源码版本标签还不能判定所有源码不兼容，需要对实际版本约束和使用特性逐项核验。本次未编译项目，未确认这些阻塞是否存在或可回移。

## Apelin 现状与其他候选

本地官方源码 `Packages/ApelinToolchain/Sources/ApelinToolchain/Support.swift` 中，CLT 15.3 对应 Swift 5.10，最低提供宿主 17.3.1，默认依据为 `verified-policy`；已验证宿主为 17.3.1 和 26.0.1。`Setup.swift:47–55` 对请求的 Swift 组件检查 `release.swiftSupport?.hostRefusal`。`Documents/Compatibility.md` 明确 iOS 16 物理宿主和 rootless 端到端运行仍未测试。

所以 stock Apelin 的政策能够解释“CLT 15.3 的 Clang 可用，但 Swift 组件未安装/未提供”。**17.3.1 不是已证明的 Swift 5.10 硬 ABI 下限；也不能据此反向断言它能在 16.1.1 运行。** 当前记录只证明政策足以拒绝 Swift，未读取该手机安装日志或 manifest，不能断言这就是其缺失的唯一原因。Procursus 工具链还需要独立发现/登记与验证，不能把它自动当作 Apelin CLT15.3 的 Swift 组件。

`kabiroberai/swift-toolchain-ios` 文档是真实的 iOS 工具链构建/打包项目，要求在电脑上准备指定 Xcode，再 `make package` / `make install`；公开 Releases 页面明确没有发行版。本次没有取得其现代 rootless、Swift 5.9、SDK17.2 组合的可核验发行记录：
https://github.com/kabiroberai/swift-toolchain-ios
https://github.com/kabiroberai/swift-toolchain-ios/releases

`gh2o/ios-toolchain-builder` 也没有公开发行版，不能据名称推荐给目标设备：
https://github.com/gh2o/ios-toolchain-builder

## 最小下一步

先在目标手机只读确认 `dpkg-query -W swift swift-5.9.2 libllvm16 libiosexec1`、`command -v swiftc swiftc-5.9.2`，读取现有 Apelin toolchain manifest 的 Swift 组件记录。不要只改 PATH 就宣称修复。

如果不存在已安装编译器，当前研究能交付的是上面的确定候选和包身份。后续单独授权验证该确切包及依赖的 Mach-O 平台、最低 OS 和强导入；再在目标手机依次验证 `swiftc-5.9.2 --version`、使用实际 SDK17.2 路径的 UIKit/SwiftUI import、链接，以及面向 iOS16.1.1 的最小 app 运行。此前保持结论为“真实原生 rootless 候选，目标组合未验证”，不要将支持矩阵改成通过。
