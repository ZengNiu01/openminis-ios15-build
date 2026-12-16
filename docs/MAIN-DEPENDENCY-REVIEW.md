# 主应用远端依赖：2026-12-06 新审查固定源码候选

本次只添加 `tools/main-dependency-*`、本文件与 `deps/main-swift/`。未把候选写成主工程原锁，未改主 PBX、现有 catalog 工具或独立 Apelin 锁。下面的版本是**本次新审查选择**，不是恢复出的上游解析结果；没有运行 SwiftPM resolver、Swift 语义类型检查或完整 iOS build。

## 已取得与验证

`deps/main-swift/catalog.json`：23 个官方源码仓库快照；19 个 SwiftPM 包候选 pin；5,549 个源码/文本元数据文件导出；684 个二进制/非 UTF8 资产仅列清单、不纳入源码交付。每个包的文件清单在 `catalog/<identity>.files.json`，逐文件记录 SHA-256、Git blob SHA-1、导出/排除原因；`provenance/` 保留真实 tag/commit/tree/acquisition 响应；`SHA256SUMS` 覆盖源码与证据元数据。原始归档（含上游仓库资产）仅在工程外 `/var/minis/workspace/main-dependency-work/archives/`，不能把该工作目录当成最终仅源码交付。

四个主应用直接包：

| 包 | 本次版本 / 真实 tag | peeled commit | 选择理由 |
|---|---|---|---|
| SwiftAnthropic | 2.2.0 / v2.2.0 | 4f9e21b94e491138003903ff6c14ab4f04b6ba6c | 满足 PBX exact 2.2.0 |
| swift-cmark | 0.9.0 / 0.9.0 | 08ddb528923cc1a6527e02b7a1aee9e516ca749a | 在 >=0.4.0,<1 内；与已有 Apelin 证据版本一致，但不冒认其为主锁 |
| SwiftMath | 1.7.3 / 1.7.3 | fa8244ed032f4a1ade4cb0571bf87d2f1a9fd2d7 | 采用真实可得最低声明版本，避免无必要升级 |
| RealTimeCutVADLibrary | 1.0.14 / 1.0.14 | b059608836a055dc0ce74ca2d0eeb19fc54cb7d4 | 在 >=1.0.0,<2 内；保留主应用使用的 v5 模型接口；远端实际无 1.0.0 tag，未伪造 |

前三者 tools 分别为 5.9、5.3、5.7；VAD tools 5.7。SwiftAnthropic 最低 iOS15、SwiftMath iOS11、VAD iOS15；cmark 未声明最低平台。tools/platform 声明满足不等于 Swift5.9.2+SDK17.2 编译通过。

## 保守的包声明闭包

候选锁：`deps/main-swift/Package.resolved.candidate.json`，原生 SwiftPM v2 形状、19 pins，另由本说明标明审查性质。它不是 resolver 输出，不能自动替代主锁或直接执行 resolve（VAD 原 manifest 仍会请求预编译框架）。

```
SwiftAnthropic -> async-http-client 1.25.2 [product 仅 Linux 条件]
 async-http-client -> swift-nio 2.78.0
                  -> swift-nio-ssl 2.27.1
                  -> swift-nio-http2 1.19.0
                  -> swift-nio-extras 1.13.0
                  -> swift-nio-transport-services 1.19.0
                  -> swift-log 1.4.4
                  -> swift-atomics 1.2.0
                  -> swift-algorithms 1.0.0 -> swift-numerics 1.0.0
 swift-nio -> swift-atomics 1.2.0, swift-collections 1.1.4, swift-system 1.4.0
 swift-nio-ssl/extras/transport-services -> swift-docc-plugin 1.3.0
 swift-docc-plugin -> swift-docc-symbolkit 1.0.0
 SymbolKit Package@swift-5.5.swift -> swift-argument-parser 1.0.1 [>=1.0.1,<1.1.0]
 swift-nio-http2/extras/ssl/transport-services -> 上述同一 swift-nio
 swift-nio-transport-services -> 上述同一 swift-atomics
 swift-cmark / SwiftMath / VAD -> 没有远端 .package 声明
```

审查保留所有根目录 `Package@swift-*.swift` 变体、环境分支和插件；25 条远端字面边均有满足范围的候选。NIO/SSL 还有 `SWIFTCI_USE_LOCAL_DEPS` 本地路径分支。未执行 manifest，未声称完成条件/变体的 SwiftPM 语义选择。DocC 是 command plugin，不是主应用必须执行的构建插件；仍完整保留源码，不执行插件。没有发现根 manifest 的 macro target。19 个经 Git API 获取的仓库逐 blob 对照官方 tree；其余 SymbolKit、ArgumentParser、WebRTC、Abseil 使用官方 codeload tar 的 PAX commit comment，再与固定 commit 归档逐文件 SHA256 比对。后四者没有独立 Git tree API 验证（公共 API 额度耗尽）。不声称验证了签名或维护者身份签名。

## VAD：不是把 wrapper 冒称完整源码

真实关系：

```
RealTimeCutVADLibrary ObjC VADWrapper.m
 -> binaryTarget RealTimeCutVADCXXLibrary
 -> 分发仓库 RealTimeCutVADLibraryForXCFramework v1.0.3
 -> 真正 C++ 实现仓库 RealTimeCutVADCXXLibrary v1.0.2
 -> WebRTC audio processing 官方维护者 fork
 -> Abseil 20230125.1
 -> ONNX Runtime（分发说明给出 1.20.0）
```

已取得 C++ 的 `c_wrapper.cpp`、`realtime_cut_vad.cpp`、`process.cpp`、`sileroV4.cpp`、`sileroV5.cpp` 等全部实际源码。对应来源和 commit：

- C++：`helloooideeeeea/RealTimeCutVADCXXLibrary` v1.0.2，`0e4217522995745712cb2684ea74bd69d80d65f1`。
- 分发仓库：`helloooideeeeea/RealTimeCutVADLibraryForXCFramework` v1.0.3，`9607ad9bc7eecca60d3af6b1be139ee5b5174c9c`；该仓库只有分发说明，不冒称包含实现。
- WebRTC fork：`helloooideeeeea/webrtc-audio-processing`，本次观察 master 固定到 `f8efa8486ac0dd463fb84e4e99be2e072c28adb8`；并未证明它就是预编译 release 使用的 revision。
- Abseil：`abseil/abseil-cpp` 20230125.1，`c8a2f92586fe9b4e1aff049108f5db8064924d8e`。原始 tag tar SHA256 `81311c17599b3712069ded20cca09a62ab0bf2a89dfa16993786c8782b7ed145`，精确匹配 WebRTC wrap 的 source_hash。

VAD 原 binaryTarget 仍记录 release v1.0.3 的 URL 和 checksum `00c4a8cd5a22e634f34d744eb06aa88a4494e12a5f9d4573989129a1f4c7e76d`；该 xcframework **未下载、未导出**，checksum 仅为上游声明，未验证 artifact 字节。

## 不能隐瞒的剩余阻断

1. ONNX Runtime 1.20.0 源码及 native 深层闭包未取得；本轮官方 codeload v1.20.0、rel-1.20.0 和相邻 v1.20.1 请求均 HTTP404，GitHub 对应 release 页面也显示404。不据此断言上游永远不存在，只记录本轮网络结果。
2. WebRTC wrap 的 Meson patch 未取得，官方 wrapdb URL 和 GitHub release 镜像超时。声明 patch_hash `112ee72052049d930396c2778fc1c6e184137905dd75d60a97dcfc386426610d` 已留原 wrap。不得生成假 patch；Abseil 本体源码已取得。
3. C++ Xcode 工程 project 层最低15.6，但实际 target 写18.2；与 iOS16.1.1/SDK17.2 冲突。上游 CMake 还把 Apple 路径写成 macOS framework 并给示例 CLI 链接 sndfile；这些不是可直接用于 Apelin 手机上的 recipe。没有擅自降低 target 或替换实现。
4. SwiftMath 的字体和二进制 metrics plist、VAD 两份 ONNX 模型按仅源码政策排除；保留全部来源、大小和摘要。因资源不完整，**不得把导出目录说成可运行的完整包**。没有删原功能或加 stub。
5. SwiftAnthropic 的 HTTP 依赖虽仅 Linux product 条件，SwiftPM 仍可能读取整个依赖图；因此完整保存包声明闭包，而不声称 iOS 必须链接整个 NIO/SSL。
6. async-http-client / NIO manifest 含 `MemberImportVisibility` 等 upcoming feature；未验证 Swift5.9.2 是否接受各 target 设置。URL 中 apple/swift-docc-plugin 与 swiftlang/swift-docc-plugin 的 rename alias 也需主线程显式处理，现有严格 catalog 不应被偷偷放宽。
7. 不合并独立 Apelin 锁，不承诺完整 App 本地闭包。候选目录不是带原 revision 的 git checkout；不可在剔除资产后 `git init` 再冒认原 commit。

## 已运行与复现命令

```
python3 tools/main-dependency-check.py
# PASS: 23 repositories, 19 pins, 25 remote edges, 5549 exported / 684 excluded
python3 tools/main-dependency-check.py --require-build-ready
# 必须 exit 2：源码/锁完整性不等于 source-build-ready
python3 tools/main-dependency-tests.py

# 取得/重新检查官方 refs、源码；不运行其 install/build 脚本
python3 tools/main-dependency-fetch.py
python3 tools/main-dependency-extra.py
python3 tools/main-dependency-export.py
python3 tools/main-dependency-check.py
```

网络取得工具依赖工程外工作目录原件；检查工具默认纯离线、可在重新安置的工程中使用。`src/n` 是 NIO 源码路径别名：本宿主长路径会静默截断文件名，已通过缩短目录并对全部导出文件回读/集合比较解决，而不是删掉两个测试源码。不要将 `SWIFTCI_USE_LOCAL_DEPS=1` 与这些缩短别名直接组合使用（上游 sibling path 未被改写）。

主线程若要采用候选，应另建审查提交，将范围验证、官方 alias、现有独立锁冲突、资源政策和 native-source recipe 一并处理后，才显式批准主锁；本轮没有替主线程做此写入。现有 `minis-source-catalog.py --lock` 要求 src/ios 下真实 Package.resolved，不能直接把本候选路径喂进去或伪装原锁以绕过门禁。
