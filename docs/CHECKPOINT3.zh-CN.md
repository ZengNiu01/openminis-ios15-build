# 检查点3：RootHide 工具链续接与服务生命周期修复

日期：2026-12-06。这是完整源码续接检查点，**总进度仍50%**；不是最终可直接编译、安装运行的合并应用。最终只交源码的目标不变，不要求用户改用 Mac 或升级手机系统。

## 基线与证据

从检查点2完整源码 ZIP 恢复：SHA256 `8b9c5f0346af741df8da75532f3dff9a82c96d250f9c9bef78139c6feb6f9b3f`，7895成员，7894个清单文件全部CRC/大小/SHA及落盘回读一致。恢复后先运行原完整门禁，170测试、34组通过。没有覆盖旧0.1/0.2归档。

恢复上一会话到2026-12-06 01:05的后续记录，纠正共享旧HANDOFF尚未包含的状态：

1. Swift5.7.2 已能启动、SDK17.2 SwiftUI 检查失败，是先前对用户截图的解释。本轮未重读原截图或取得原始编译器输出。
2. 用户明确要求 RootHide 版安装包。以前报 Dopamine rootless，不把这两个情境自动等同；当前 bootstrap 具体版本仍待设备证据。
3. 上一会话实际下载并验 hash 的 RootHide Swift5.9.2 包为 `iphoneos-arm64e`，360066068字节，SHA256 `2e537e935dd7d1095d96f7085fd0e17ef602972d18a2ff868f08fd93f4a3ef81`。恢复的工具结果包括 dpkg 元数据、路径和独立 sha256sum；本轮没有重新下载/重验该原包，也没有收到手机安装/启动/SDK检查结果。
4. 包依赖不等于已交付齐全。候选和设备验收标记分别记录于 `Packaging/MinisDevKit/swift-ios16-candidate.json`；原始证据摘要在 `docs/verification/continuation-20261206/`。

## 新增设备步骤

`tools/probe-swift592.sh`：纯sh，不依赖手机上的 Python/make/git。只在原生 iOS 设备终端执行已安装的5.9.2，拒绝错误宿主和版本；从原生PATH/明确指定路径解析，不假定固定 `/var/jb`。在临时目录中做一次Foundation/UIKit/SwiftUI类型检查，清理样本和缓存，不重复Objective-C、不安装或注册工具链、不链接/签名/安装完整应用。所选SDK版本仍由Apelin界面确认，不凭路径名称冒认17.2。

18项新增控制流夹具覆盖版本边界、参数/空SDK、路径空格、错误宿主、源码写入失败、编译器异常和信号清理。它们使用假设备/假SDK/假编译器，不算Swift语义编译。运行方法见 `ROOTHIDE-SWIFT592-NEXT-STEP.zh-CN.md`。

## 服务生命周期实质修复

独立审查发现：旧 postinst 在 bootout 后直接 bootstrap，再看任一域中是否能 print 同名标签；旧任务尚未卸完也会满足该条件，产生更新假成功。

本轮仅修改自己的 `Packaging/MinisDevKit/postinst`、`prerm`、`postrm`，未改上游维护脚本或用户数据策略：

- 保留 RootHide 的 system+plist 重定向形式，另清 system/user501/gui501 的本服务标签。
- postinst 在全部旧标签消失前不启动注册；等待有界，超时明确失败，不把旧job当新job。
- 注册后仍实际查询标签，不只相信 bootstrap 的返回码；保留失败诊断。
- prerm补齐多域清理；postrm仅remove/purge兜底清服务与uicache，upgrade时不误停替换后的任务。
- 不删除聊天、工程、缓存或App Group数据。

9项新增生命周期夹具验证残留超时、延迟卸载、RootHide域重定向、成功返回但未注册、保留错误消息、多域清理和升级/数据保留。测试把维护脚本的全部数据路径和工具重定向到临时夹具；没有在主机或手机执行真实安装、launchctl或卸载操作。

这关闭的是源码层的旧job误判成功缺口，**不是daemon/XPC健康检查或真机服务验收**。

## 仍需解决

- 5.9.2 在手机上的真实启动与所选SDK导入；随后处理完整6.0/6.1依赖/语言6需求。
- 主应用权威锁、完整固定依赖闭包和默认资源/缓存recipe。
- daemon/workers最终dyld加载闭包、RootHide安装补丁/信任、XPC和用户数据实际验收。审查指出兼容库仅复制到worker目录，而daemon位于上层；若其实际引用这些库，需要按真实load commands修复，当前未声称已解决。
- AgentWidget最低16.2高于当前宿主16.1.1，仍需单独设计/编译验证；iOS15移植未完成。
- 完整Minis+3扩展+6服务的编译、链接、签名、安装/启动和功能回归。

统一回归为197项测试、37组门禁；部分expected exit2表示已知阻断仍被正确报告，不是构建成功。以随包 `docs/verification/continuation-20261206/final-qa/TEST-RESULTS.json` 和独立解包回归记录为准。所有完整iOS构建/安装验收标志继续false。
