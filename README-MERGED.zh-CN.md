# Minis × Apelin：源码整合工作版

基线：**Minis iOS 1.15 (Build 1)**，commit `1a71df0f381cefde80bf912b723de6f9831bc177`；**Apelin 0.4.12 (Build 45)**，commit `768c3a2839db2c2a87759e1b768a3d2e17efc4f3`。

## 2026-12-06 接续：检查点 3

在有效检查点2上恢复并回读全部7,894个清单文件，补入上一会话的 RootHide 安装要求和两种 Swift5.9.2 原包证据；原0.1/0.2归档不改。新增 `tools/probe-swift592.sh`，不依赖 Python、不重复 Objective-C，针对已安装5.9.2做原生 iOS/版本/所选SDK的最小检查；优先阅读 `docs/ROOTHIDE-SWIFT592-NEXT-STEP.zh-CN.md`。新增18项 shell 控制流夹具；另修复安装脚本把未卸完的旧服务误作注册成功的问题，补齐多域卸载、等待和失败输出，新增9项生命周期夹具。未做真机 Swift 编译或服务安装验收，整体进度仍50%。详见 `docs/CHECKPOINT3.zh-CN.md`。

## 当前交付性质

这是**源码整合检查点，不是已经完成设备编译验收的最终版**。只交付源码、脚本、来源清单和检查结果，不交付 IPA/DEB、SDK、工具链、用户凭据。

已接入的代码路径：Minis 设置中的开发中心、`minis-dev` 原生 CLI、独立命名的 Apelin 服务协议、工程模板/工具链/SDK/构建/签名/打包/安装任务调用、工程范围文件编辑与日志诊断。实际工作由内嵌 Apelin 的守护进程与 mobile 身份工作进程承担，**不是启动另一份已安装的 Apelin 应用**。

## 文件入口

- `src/ios/DevelopmentKit/`：Minis UI、CLI、权限和服务桥接。
- `DevKit/Apelin/`：完整 Apelin 上游源码的隔离分支，保留 MIT 声明。
- `DevKit/APELIN-VENDOR.json`：原文件/改后文件 SHA-256，列出命名隔离变化。
- `src/ios/Minis.xcodeproj/`：保留原工程，并加入本地 ApelinCore/ApelinProtocol 包与开发中心源码。
- `build-apelin.sh --device-build`、`scripts/apelin-build.sh`：实际 Apelin 源码编译入口。
- `tools/minis-compile.py`、`tools/devkit-build.py`、`tools/minis-stage.py`：主应用混编、独立开发引擎编译、签名打包。
- `deps/apelin-native.py`：iSH/LAME/fakefs 原生依赖构建适配。
- **先读 `docs/DEVICE-BUILD.zh-CN.md`**；`docs/APELIN-BUILD.md` 是保留的历史预检说明，不等同于真实构建入口。

## 设备构建尚待完成的实质工作

上传 ZIP 的空 `deps/ish` 已按原 gitlink **`0fd17a135e78b7a0cf08a4f5831217bbb76ed22f`** 恢复；来源与归档摘要在 `deps/ish-source.json`。iSH/LAME/fakefs 设备构建适配和实际应用/引擎编译驱动已补写。仍未配齐定制 FFmpeg、Rclone、完整 Swift 依赖缓存和 Apple 资源编译能力；原有 macOS/Xcode 脚本作为上游参考保留，未冒充设备脚本。

Apelin 本身支持在设备编译程序，不表示它可以直接编译任意 Xcode 工程。Minis 主目标最低 iOS 16.0、Swift 语言模式 5，但源码涉及更新的 SDK 声明和宏；需要匹配的 Swift 编译器和真实 iPhoneOS SDK。实际编译设备已确认是 **iPhone 13 Pro Max（A15）/ iOS 16.1.1**，先前报 Dopamine rootless，随后明确要求 RootHide 安装包，具体当前 bootstrap 版本仍待输出。已装 Apelin CLT15.3 与 SDK17.2 等。早期截图确认 Clang15.0.0＋SDK17.2 的 Objective-C 检查成功；后续会话记录 Swift5.7.2 已可启动，但 SDK17.2 SwiftUI 检查失败。RootHide Swift5.9.2 尚无设备执行结果。详见 `docs/CLT15.3-IPHONE13PM.zh-CN.md`。

已找回上轮原生工具链研究，并补入 `docs/IOS16-SWIFT-CANDIDATE-EVIDENCE.md` 和 `Packaging/MinisDevKit/swift-ios16-candidate.json`。普通 rootless 与 RootHide Swift5.9.2 两种原包均有上一会话下载/验 hash 记录，本轮只恢复这些证据，未重新取得原包或验证设备组合；不冒充 CLT15.3 的 Swift5.10，也不作为 Swift6 替代。旧 `tools/inspect-apelin-components.py` 保留为已有 Python 时的只读盘点工具；本次默认设备步骤改为无 Python 依赖的 `tools/probe-swift592.sh`，不自动安装或注册工具链。

因此：先运行构建预检，按报告补齐依赖。若报告构建驱动尚未实现或工具/源码缺失，即为当前真实状态；不得把预检通过、静态测试通过或源码 ZIP 校验通过当作完整应用编译通过。

## 安装和运行边界

安装能力仍依赖目标设备支持的 jailbreak bootstrap、有效签名/信任注册、Irisin 4.7.3+ 的真实响应和经验证的产物。保留上游的审计令牌、路径、root 所有权、私有 entitlement 与产物摘要检查；没有把安装改成任意 root shell。

独立开发引擎使用 `dev.openminis.devkit.service`、`minis-devkitd`、`/usr/libexec/minis-devkit` 等命名；不覆盖原 Apelin 的工程或服务。主应用仍使用 `com.openminis.app` 身份，后续设备安装前需要评估与原 App Store Minis 的冲突及数据迁移。Apple 云服务/推送及 App Group 能力也需要实机核验，增加 entitlement 不等于服务已经可用。

## 许可证

Minis 原有 GPLv3 保留；Apelin 的 MIT 声明与第三方许可证保留。新增桥接按 GPL-3.0-or-later 标注。`README.md`、`BUILDING.md` 为原 Minis 上游说明；本文件及 `docs/APELIN-BUILD.md` 才描述这份整合分支的状态。
