# 使用 Apelin 编译合并源码

**当前是设备构建移植源码版，尚未通过完整 iOS 编译与运行。** 主程序、开发服务和原生依赖的实际命令已实现；依赖缓存与 Apple 资源编译工具尚未配齐，因此这个源码包仍不是“解压后一键编译成功”的最终版。

## 目标

保留 Minis 的聊天、模型、工具、浏览器、iSH Linux、媒体和备份等功能，接入 Apelin 的工程模板、工具链/SDK、源码编辑、构建签名、打包和安装任务。内置开发服务使用独立的 `dev.openminis.devkit.service`，不是调用另一份已安装 Apelin 的 UI。

交付只含源码；你在自己的 Apelin 设备编译，成功后生成对应 bootstrap 的 `.deb`。本次没有生成或交付可安装应用。

## 导入

1. 在 Apelin 准备**带 Swift 的工具链**和它支持的真实 iPhoneOS SDK。
2. 新建 Empty / external 工作区，将整个源码根目录导入；保留 `src`、`deps`、`DevKit`、`tools`、`scripts`、`Packaging`。
3. 已有工作区保留其 projectID；只补 `apelin-project.json` 的 `external` 字段。
4. 先看清单：`sh build-apelin.sh --plan`。这只输出目标清单。
5. 依赖诊断：`sh build-apelin.sh --check --json`。此历史预检仍保守报告不具备完整构建条件。
6. 真正 Apelin Build 运行 `scripts/apelin-build.sh`，再进入 `--device-build`；要求下面的实际依赖配置。

## 构建入口

- `tools/minis-compile.py`：主应用和三个扩展的实际 `swiftc` / `clang` / `clang++` 混编，生成 Swift 头再编译 ObjC，检查 Mach-O 和资源输入摘要。
- `tools/devkit-build.py`：独立守护进程和五个工作进程的实际 Swift 编译/链接。
- `deps/apelin-native.py`：iSH、LAME、fakefs 根文件系统的原生构建。
- `deps/apelin-ffmpeg.py`：独立的定制 FFmpeg 6.1.2 设备构建；要求本地官方源码归档及摘要，明确关闭可选 Metal 过滤器。
- `deps/apelin-rclone.py`：同一 Go c-archive 的 rclone/Tailscale 设备构建，再创建 device XCFramework。
- `tools/devkit-cache-build.py`：在具备原生 SwiftPM 和完整本地源码镜像时构建引擎依赖缓存；遇到未经移植的 binary target/plugin 会报告阻断。
- `tools/minis-stage.py`：核对本次源码与完整产物摘要，签名后读回 entitlement，按 rootless/RootHide 布局生成一个 `.deb`。
- `tools/minis-device-build.py`：按顺序调用上述主应用、引擎、签名打包；从不安装。

Apelin external 编译使用它提供的 `SDKROOT`、`APELIN_TOOLCHAIN_BIN`、`APELIN_BOOTSTRAP`、`APELIN_PREFIX`、`APELIN_ARCHITECTURE` 和专用产物目录。选择 **Release**；首版完整应用驱动未支持 Debug。

独立设备终端示例：

```sh
sh build-apelin.sh --device-build \
  --bootstrap rootless \
  --output /absolute/fresh/output
```

在 Apelin Build 中无需手填 bootstrap，external 环境提供这些值。RootHide 的 Debian 架构为 `iphoneos-arm64e`，应用本身仍编译成兼容的 Mach-O arm64。

## 还必须准备的输入

把 `device-build.local.json.example` 复制成 `device-build.local.json`，填入**真实且已核对摘要**的应用与引擎依赖缓存清单。示例占位符不构成有效配置，脚本不会自动信任或生成伪造摘要。

缓存不是另一台机器编好的 Minis 主程序：主应用、三个扩展、守护进程和工作进程都必须由本次驱动从源码编译。缓存只允许经过核对的依赖模块/库和编译后资源，包含源码与构建配方、SDK、工具链、产物摘要绑定。

尚缺的具体内容：

- 定制 FFmpeg 6.1.2 的官方本地源码归档和真实设备构建产物；设备脚本已写入，但完整 FFmpeg 设备编译未执行。
- 可在设备运行的 Go 1.25.5+、固定模块缓存，以及 rclone/Tailscale 的真实构建产物；构建脚本不代表 Go 工具链已经存在。
- 主应用 SwiftAnthropic、cmark、SwiftMath、VAD 的全部源码/二进制依赖及离线缓存；完整的主应用缓存自动生产器仍未完成。
- Apelin 引擎的完整传递 SwiftPM 源码镜像与资源访问器缓存；已提供缓存生产器，但上游 binary target、host plugin 的设备端源码移植仍有阻断。
- `xcassets`、storyboard、string catalog 等资源的真实编译能力，或者与全部当前输入摘要一致的资源缓存；裸复制资源不算编译。
- 与上述源码实际兼容的 Swift/SDK 组合。主程序最低运行系统 iOS16，不表示 SDK16 或任意旧 Swift 可以编译全部代码。

因此，**没有这些输入时，Apelin Build 明确失败并显示缺项，这是当前已知阻断，不是配置一个令牌就能解决。** 本文不把假构建或空 `.deb` 作为交付。

## 签名、安装与数据

`Packaging/MinisDevKit/Minis.entitlements` 是单独的越狱构建 profile，包含开发服务的客户端身份，保留原 Minis App Group 和数据容器；原 App Store `Minis.entitlements` 不修改。`minis-stage.py` 明确使用专用配置并核对签名读回。`src/ios/Configs/Minis-Jailbreak.xcconfig` 说明该签名路径，App Store 常规配置保持原状。

生成的包安装 `Minis.app`、独立服务、工作进程和六种工程模板，使用 Irisin 4.7.3+ 安装所构建的项目包。实际系统信任、XPC、Irisin 接纳、App Group、Apple 云能力、通知与保留数据的安装升级行为仍需真机验收。主 bundle ID 目前保留 `com.openminis.app`，与你已有官方 Minis 的并存/迁移没有验证。

## 验证范围

自动化覆盖源码协议、并发文件隔离、真实 C 文件打开器、模板实例化、实际 PBX 目标清单、缓存/产物拒绝条件、签名配置和双布局。Linux 上真实构建了 Linux AArch64 VDSO 与一个 iOS arm64 AOT 空功能对象库（有效编译对象，非空文件）；没有编译完整应用，也没有执行 iOS GUI、安装或重启操作。

详细资料：`DEVICE-DRIVER.md`、`DEVKIT-BUILD.md`、`DEPENDENCY-CACHE.md`、`NATIVE-DEPS.md`、`FFMPEG-DEVICE.md`、`RCLONE-DEVICE.md`、`APELIN-BUILD.md`（历史预检说明）、`src/ios/DevelopmentKit/INTEGRATION.md`。
