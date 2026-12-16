# 并行审查 D：第三轮补丁与云端入口

审查快照：2026-12-08 17:20–17:30 UTC。仅读取 `/var/minis/workspace/mdv`；检查脚本、隔离副本、报告均位于 `/var/minis/workspace/round3-independent-review/`。没有修改主工程、触发 CI 或打包 ZIP。

**结论：未发现 P0；发现一个可复现 P1——活动 CLOUD-SOURCE-MANIFEST.json 过期，文档推荐的上传入口会拒绝当前源码。六文件补丁本身合并完整，未发现新的确定性类型/可用性错误。当前累计源码尚无 macOS/Xcode 编译成功证据。**

## P1：最终交付清单过期，阻断推荐上传路径

`CLOUD-SOURCE-MANIFEST.json` 当前 SHA256 为 `aa16522e5c4acffcb49bbbfebd07ce1e878694d718013ca8a35b32a95ec5da45`，列出 40,459 个成员。逐成员只读验证发现 **39 个成员哈希已变化**。首个就是 `.github/workflows/cloud-build.yml`（清单第19行），此外包括六个第三轮文件、port.json、root/导航相关文件和部分验证日志。

同时，清单没有以下新增文件：

- `src/ios/DevelopmentKit/DevelopmentAgentSessions.swift`
- `src/ios/DevelopmentKit/DevelopmentRootOwnerCheck.swift`
- `src/ios/DevelopmentKit/Tests/test_navigation_runtime.py`
- `src/ios/DevelopmentKit/Tests/test_root_authorization.py`
- `tools/test-round3-integration.py`

影响已直接复现：调用上传模块的 `prepare()`，将 Git 调用替换为禁止执行的哨兵，得到 `ValueError: Changed delivery file: .github/workflows/cloud-build.yml`，尚未触达 Git。`scripts/cloud-upload.py:13` 读取清单、`:25` 拒绝文件摘要变化、`:27` 才执行 git init、`:43` 固定使用该清单；`CLOUD-BUILD.zh-CN.md:23` 推荐的命令因而无法上传当前树。

**建议：主执行完成所有修改后、统一封包前，重新生成当前交付的 CLOUD-SOURCE-MANIFEST.json，保留符号链接目标/类型/模式信息，纳入新增源码、测试与证据，重新计算相关计数。历史 SOURCE-MANIFEST.json 继续保留历史身份，不应伪装成当前源码证明。对最终导出树重新验证成员集合、文件摘要、符号链接目标和 ZIP 内容；最好在独立导出副本实跑上传 prepare（不 push），确认能生成 Git 索引并包含新增源码。**

这个 P1 属于最终交付门槛；直接 checkout 后的 Xcode 编译并不读取该清单来选择源码。

## 六文件补丁与功能保留

附件 SHA256 与给定值一致：`5ab9a371d1d154acdee4560300221b98c922026c1afcd4b2f8c94bd9e63b4d5e`。ZIP CRC 无错误，内部 SHA256SUMS 的33个记录全部通过。在独立副本对 original/ 重放 source-fixes.patch，退出0；六文件全部匹配 fixed/，当前六文件也逐字节匹配 fixed/。旧交付清单中的这六个摘要均等于附件 original/，与主实现 merge-report 的 baseline-identical 记录一致。

| 当前相对路径 | 当前 SHA256（与 fixed 相同） |
|---|---|
| `deps/build_ffmpeg.sh` | `636b48ae3b532e86b6a1d917d132af78b3500eee81f326fa7a18ef51668816d7` |
| `src/ios/AgentWidget/AgentWidgetBundle.swift` | `f0ad33779790d247fedbdfaaaaef108fbc079a552b71ea9edb0520f65f9d5683` |
| `src/ios/Views/ContentView/ContentView.swift` | `011006a646a539926aadb3040c467551a7400428a63231e21d696837225fdd07` |
| `src/ios/Views/ContentView/Support/MacOS27GlassWorkaround.swift` | `c4c28a0324a6d4c324e136ab4728ee78094df34ab46eb16790bfa3d8dae636b3` |
| `DevKit/Apelin/Packages/ApelinAgent/Sources/ApelinAgent/Tools/ToolRunner.swift` | `1be1e26541a576cefd0cec6cd853f3900906a6ed39bfff6c034c60763d351e8f` |
| `deps/agent-port59/agent-kwwk/overlay/ApelinAgent/Sources/ApelinAgent/Tools/ToolRunner.swift` | `3db0d85dab619446f74d6a0b1e63215156acb02a7cf82da037888ba8a3a0aaf3` |

- FFmpeg `:275–280` 保留 iOS compiler/sysroot，同时明确 macOS host clang/target/SDK/linker；`:324–331` 在并行编译前构建、签名、校验并实际执行 bin2c。已从锁定的 FFmpeg 6.1.2 archive 核对 configure 的 host 参数、common.mak 的 HOSTCC/HOSTLD recipe 和 bin2c 的三参数接口，未见参数错位。`tools/cloud-native.py:101–102` 的 stage 复制当前 build_ffmpeg.sh，未退回历史脚本。
- Widget `AgentWidgetBundle.swift:12` 的 availability helper 使用显式 return，保留 iOS extension16.1以上 Live Activity 与旧 Widget 互斥分支；未发现重复 Widget 注册。其 opaque return 与系统可用性行为仍需要真实 Swift 编译确认。
- ContentView `:993` 调用 `@MainActor` 的 `performInitialLoad()`（`:1337`）。已将原 `.task` 与新 helper 归一化比较，除明确审阅的加载/过滤拆分和 String 转换外，函数内容逐句一致。通知优先级、快捷动作、分享、crash-loop恢复、launchScreen、折叠文件夹、alarms、remote refresh 都保留。`listSessions()` 实际返回 `[ChatSession]`，与新显式类型一致。
- MacOS27GlassWorkaround `:95–100` 仍同时受 compiler>=6.2 和 iOS26 availability 保护，泛型 ShapeStyle 背景改走系统 toolbarBackground，未丢失 isActive 条件与 visibility adapter。
- 主 ToolRunner `:199/:201/:226/:228/:339/:412/:994/:1096` 共8处限定为 KWWKAI.JSONValue；overlay 同为8处。主文件已有 import KWWKAI；该模块重导出 KWWKAuth 的 JSONValue。port.json 的 overlaySHA256 与实际一致。

## 源码成员与 CI 完整性

解析实际 PBX 的 Release inventory：Minis 主 target 共757个源码条目，三个扩展均被主 target 的构建/嵌入闭包包含。DevelopmentKit 与 ContentView 都是绑定到 Minis 的 filesystem-synchronized group（project.pbxproj `:1455/:1467/:1472/:2794`）；新 `DevelopmentAgentSessions.swift`、`DevelopmentRootOwnerCheck.swift`、ContentView.swift 和 MacOS27GlassWorkaround.swift 均在真实 inventory 中。Widget bundle 在显式 Sources `:3675`。未发现重复源码成员。

只有两个预期生成文件在 checkout 尚不存在：DebugSkillGenerated.swift、ProviderCustomizationGenerated.swift；对应生成 phase 与 output 声明见 PBX `:3050–3070`，不视为源码遗漏。Apelind inventory 包含 AgentHandler、AgentApprovals、AgentRunCode，均无缺失成员。App PBX SHA256：`474e37f5cee433cddb469b5d260fc93a708b63f77b3da4b1fa2d3c30c461b787`。

当前 workflow SHA256：`582c3c4429a4c4945a0b44b08e92e494e4ac72a94d91d51eb21533027d723af8`。

- `.github/workflows/cloud-build.yml:31/:42` 保留 macos-26 默认及 Intel 手选；`:52–53/:68/:82` 保留 Go1.25.5/nojsonv2/Python3.12；`:77–78` 安装 LLVM/lld；`:85–92` Metal 检查与官方下载；`:94/:104` 诊断包装与失败日志上传保留。
- 活动 workflow/scripts/cloud* 未引用 cloud-round3-parts、patch-round3-* 或附件 source-fixes.patch；不存在编译时再次叠补丁。reference 工作流仍位于证据目录。
- cloud-build.sh `:45` 用 rsync 建独立全树工作副本，`:58–61` 执行真实 resolver 和主 App/六服务 build；cloud-prepare 在副本中修改包约束/工程，不覆盖这六个修复文件。
- cloud-native.sh `:26–42` 保留 Apple clang 与 Homebrew LLVM/lld 分工、清理移动 SDK flags；`:56–58` 强制 Go 合约；`:76–78` 保留真实 ELF link probe。真实 rootfs ZIP 与 RootfsPatch 哈希检查通过。
- cloud-build.sh 保留 set -euo pipefail；cloud-diagnostics.sh `:12–13/:29` 读取 PIPESTATUS[0] 并原样退出。独立失败 fixture 的真实退出37通过 tee 和诊断输出后仍返回37。

历史 Swift59 port 的 original inventories/transform规则仍有已披露失败，旧 ToolRunner patch文件也不是本轮 overlay 的再生来源；当前 CI 使用现代 Package.swift 与主源码，不调用 assemble.py，故不列为当前云端P1。继续保留“离线候选未完成编译”的边界即可，不要把其测试失败改成成功或靠覆盖历史来源摘要掩盖。

## 本次验证与成功声明边界

本次通过：round3 8项、cloud wiring26项、cloud-prepare隔离fixture14项、build-identity8项；四个关键 Bash 脚本语法检查；真实资源摘要；PBX inventory；附件CRC/内部摘要；独立patch重放；ContentView逐句保留；诊断退出码fixture。cloud-prepare --plan-only 返回 planned-unverified。

本机无 swiftc/Apple SDK，未做 Swift typecheck、Xcode编译/链接或设备运行。附件 README 报告的成功 run48083188229 / bb519b7ea23bceba28e7f03fed539be7469877e1 属于历史构建，完整run8日志未包含；ROOT-INTEGRATION 文档当前第61行正确限定了这一点。**最终对外应说“第三轮补丁已合并并通过本地静态/fixture验证；本次累计源码云端构建尚未执行/验证”。**

主执行的剩余动作：完成其他并行审查修改 → 刷新当前交付清单 → 在独立导出树验证上传和全成员一致性 → 统一打包；后续真实新run必须绑定最终提交与source-checkout证据，才能声明本次累计源码编译成功。
