# 本次目标：iPhone13 Pro Max / iOS16.1.1 / RootHide 安装要求

2026-12-06 接续更正：先前宿主记录为 Dopamine rootless；用户随后明确要求 RootHide 安装包。当前 bootstrap 的具体发行版和版本仍待设备输出，不把先前普通 rootless 路径视为当前 RootHide 的固定路径。

用户确认：A15 的 iPhone13 Pro Max，实际编译宿主为 **iOS16.1.1**；已安装 Apelin CLT15.3，SDK17.5、17.2、16.1、15.2。希望最终应用覆盖 iOS15–17，继续只交源码。

## 已核实的限制

来源：`DevKit/Apelin/Packages/ApelinToolchain/Sources/ApelinToolchain/Support.swift` 的15.3记录。

| 项目 | 当前结论 |
|---|---|
| CLT15.3 的 Swift | 5.10 |
| 官方已验证支持的 Swift 宿主下限 | **iOS17.3.1，属于 verified-policy** |
| 你的实际宿主 | **iOS16.1.1，低于已验证范围；不是已经证明绝对不能启动** |
| CPU | A15满足已声明LRCPC条件；这不替代系统依赖 |
| CLT15.3 的 SDK 上限 | 17.4 |
| 现有 SDK 中优先配对 | **17.2，Apelin声明已验证** |
| SDK17.5 | 超过CLT15.3声明上限，不设为本工程默认 |
| SDK16.1/15.2 | 不是当前完整Minis源码的自动兼容方案；旧SDK不回移新API |

用户截图现已报告：CLT15.3的Clang15.0.0可启动，配合SDK17.2为arm64/iOS16.0做Foundation/UIKit和Objective-C语法检查成功exit0；**未找到swiftc，未进行Swift/SwiftUI检查**。这确认了C族工具可用，但没有Swift编译能力证据。

更正：`SwiftToolchainSupport.minimumHostBasis`默认是 `verified-policy`，研究文档明确17.3.1是最早实际测试过的宿主；并非已证明iOS16.1.1绝对不可能运行Swift。原版setup仍按该支持策略拒绝Swift组件，可能与只安装C族有关。需要只读核对组件/路径后做真正适配，不能用删除检查或修改版本号冒充成功。

截图中“项目最低部署15.0”属于探测项目，不改变本合并Minis目前16.0/16.2的最低目标。

## 当前下一步：RootHide Swift 5.9.2 原生探针

**已完成的 Objective-C 检查不再重复。** 2026-12-05 23:26 用户截图的上一会话解释记录：Swift5.7.2 能启动，但 SDK17.2 的 SwiftUI 检查失败，报告编译器/模块版本不匹配。本轮只恢复了该会话记录，未重新读取原始截图或取得编译器原始日志。

上一会话随后交付 RootHide 官方 Procursus `testing` / `iphoneos-arm64e/1900` 的 Swift5.9.2 原包，360,066,068 字节，SHA256 `2e537e935dd7d1095d96f7085fd0e17ef602972d18a2ff868f08fd93f4a3ef81`；恢复的工具结果含 sha256sum、dpkg 控制字段和编译器路径。包已在上一会话验 hash，不是本轮重新下载/复核原包。尚未收到该版本在设备上安装、启动或 SDK 导入的结果；依赖包也未交付齐全。记录见 `docs/verification/continuation-20261206/recovered-device-toolchain.json`。

把 `tools/probe-swift592.sh` 放入 Apelin 项目，选择已有 **iPhoneOS17.2 SDK**，在原生 iOS 项目终端执行：

```sh
sh tools/probe-swift592.sh
```

若单独把脚本放在项目根目录，用 `sh ./probe-swift592.sh`。无需 Python、make 或 git。脚本优先找原生终端 PATH 的 `swiftc-5.9.2`，也接受 `--swiftc /绝对路径` 和 `--sdk /绝对SDK路径`；不扫描随机 RootHide 根目录，不假定 `/var/jb` 存在。确认真实版本恰为5.9.2之后，只做 Foundation/UIKit/SwiftUI 的 Swift 类型检查。它会执行已安装的编译器，并在临时目录写样本与模块缓存，结束或收到终止信号时清理；不安装、不注册、不改系统工具链，也不检查 Objective-C。

请保留完整输出，尤其 `device`、`compiler`、`sdk_path`、`swiftc_version_exit`、`swiftui_typecheck_exit` 和 `result`。脚本检查的是实际传入的 SDK，并未凭目录名称验证 SDK 版本；运行前需在 Apelin 确认选中了17.2。探针通过只代表最小导入检查，不代表链接、安装、完整 Minis 编译或 Swift tools6.0/6.1 依赖已解决。详细用法见 `docs/ROOTHIDE-SWIFT592-NEXT-STEP.zh-CN.md`。

旧 `inspect-apelin-components.py` 保留用于已有 Python 的只读盘点；其自动固定目录部分仍偏普通 rootless，不作为当前设备必跑步骤。旧 `probe-apelin-clt153.sh` 保留为历史综合探针，不再作为本次默认命令。

本项目不建议通过升级系统来解决此诊断：升级可能改变现有越狱可用性，本任务没有执行任何系统升级/设置修改。

## 已落入源码的本轮修改

- 新增 `Packaging/MinisDevKit/compatibility.json`：保存真实设备、SDK和已知源码要求。
- 新增 `tools/minis-compatibility.py`：分开报告实际宿主、用户提供配置、SDK、Swift和包清单要求；现通过 `devkit-source-requirements.py` 按实际原生产品/target闭包取需求，不再扫描所有上游包推断最高版本。`--inspect`只读元数据，零退出仅表示报告产生；`--source-scope mainapp|devkit|all`只改变报告范围，完整设备构建始终检查全部服务和worker。
- 新增主应用固定版本目录/锁门禁 `tools/minis-source-catalog.py`，目录 `Packaging/MinisDevKit/main-source-catalog.json` 明确记录当前缺主应用锁、内嵌锁作用域冲突与远端manifest读取失败。它不是完整缓存recipe，也不会猜版本或自动升级。
- `device-build.local.json.example` 选择 `dopamine-rootless-clt15.3`；实际编排器在缓存/编译之前检查兼容条件。
- 为后台位置 iOS18诊断字段、iOS26持续处理任务、iOS18WritingTools、预览presentationSizing和Swift6的 `@retroactive` 加编译期旧工具链路径。SDK17.2继续使用原有位置/音频后台、系统文本与默认sheet。
- 新增 `minisOnGeometryChange`：替换6处调用，旧SDK使用Preference传递、去重、异步投递和消失时取消，保留尺寸与屏幕位置计算；该后备的真机异步渲染行为尚未验证。
- 隔离10处玻璃效果、两处导航栏新API和Debug滚动观察，旧工具链使用各处原有后备外观，保留待发消息气泡优先级。
- HealthKit按SDK宏隔离17.4/18/26.2新类型；旧SDK对应命令明确返回不可用，不假装已有健康数据。
- 没有降低部署目标，未假称iOS15移植完成。

## 仍未解决的源码问题

实际闭包已确认：Runestone未被当前Minis主程序及六个服务/worker使用；主程序单独编译的本地可达包只有ApelinKit（tools5.9），其声明解析包络另列tools6.0，不混作源码语法需求。完整合并范围仍包含真实 `WorkerAgent → ApelinAgentWorker → ApelinAgent → kwwk` 路径，ApelinAgent清单需要Swift tools6.1及语言模式6；`WorkerEnvironment`/`WorkerBuild`可达ApelinFormats、ApelinToolchain，需tools6.0，其中ApelinFormats使用语言模式6。当前CLT15.3是Swift5.10。应逐一移植源码和依赖，单改 `swift-tools-version` 不成立。已审查的几何/玻璃/导航/健康新API已补编译期后备，但还没有Apple SDK下的完整Swift/Objective-C语义编译，不能称所有新API引用已清零。

恢复源码中没有主应用 `src/ios/Minis.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`。现有七份锁属内嵌Apelin，各scope对libarchive.xcframework存在1.0.0/1.0.1差异，不能直接合并或借用为主应用锁。详见 `docs/MAIN-SOURCE-CATALOG.md` 和 `docs/SOURCE-REQUIREMENTS.md`。

应用目前最低运行系统16.0，小组件16.2，含NavigationPath/AppIntents/WeatherKit等iOS16结构，**iOS15支持未完成**。即使Swift宿主问题解决，仍须完成已列的默认依赖/资源配方及完整真机编译验收。

因此当前源码仍是移植检查点。此文件是针对你实际设备的限制与诊断说明，不是完整可编译成功声明。
