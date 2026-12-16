# Minis × Apelin：iOS16 源码续接检查点 2

## 性质与目标

**源码集成进度仍约50%，不是最终可编译交付。** 本检查点完整包含前一源码包、CLT15.3兼容补丁和本轮新增代码，避免下次再次手工找补丁。仅交源码、来源、脚本与测试证据；没有IPA/DEB、SDK或工具链二进制。

保持原目标：Minis iOS1.15为主体，保留原聊天、模型、工具、浏览器、Linux等功能，把Apelin0.4.12的工程、插件开发、工具链/SDK、编译构建、签名打包、安装与诊断接入Minis。用户在设备Apelin中编译完整合并工程，不要求Mac，不擅自删减功能或重写为Objective-C简版。

实际目标设备已确认：**iPhone13 Pro Max（A15）/ iOS16.1.1 / Dopamine rootless**。截图证明Clang15.0.0启动，SDK17.2的Objective-C检查exit0；未找到swiftc，Swift/SwiftUI未测试。本轮没有新增设备端编译或运行证据。

## 本轮实际落地

1. 严格恢复原7827成员源码ZIP，校验原包SHA256、清单7826文件大小/SHA、ZIP CRC和落盘字节；叠加已校验的28成员CLT15.3补丁。原包保持不变。
2. 找回中断前的Swift原生工具链研究：`docs/IOS16-SWIFT-CANDIDATE-EVIDENCE.md`。Procursus Swift5.9.2确有rootless编译前端文件清单；元数据独立记录在 `Packaging/MinisDevKit/swift-ios16-candidate.json`。未下载包独立验hash、未安装、未读取Mach-O、未启动编译器，不当作已验证工具链。
3. `tools/inspect-apelin-components.py` 增加swiftc-5.9.2/5.7.2、固定LLVM16/14目录和8个限定dpkg包字段的只读发现；不执行编译器、apt/dpkg，不扫描全盘、不选工具链、不改系统。新增测试覆盖路径外安装、元包误判、缺文件、目录假候选、断链/循环、异常注册表、读取上限和信息输出allowlist。
4. `tools/devkit-source-requirements.py` 按PBX生产产品与target追踪闭包。默认mainapp加全部六个服务/worker；区分编译闭包、manifest声明解析包络、语言模式和仍未知的真实语法要求。24项专门测试。主 `minis-compatibility.py` 已实际接入，并新增4项集成测试。
5. `tools/minis-source-catalog.py` 提供主应用固定版本目录/锁门禁，20项专门测试。五个直接包引用和七个产品有完整PBX覆盖；缺主锁则保留pin:null并阻断，不猜revision、不借内锁升级。checked-in目录记录远端manifest读取失败和内锁scope冲突，不将未知binary/macro/plugin记录成没有。
6. `tools/check-integration.py` 统一可复跑检查入口，绑定源码逐文件摘要，检测测试前后源变更；对当前缺锁/未解析闭包采用显式负向门禁，并检查报告语义，避免脚本异常退出被算作通过。

## 核实后的真实构建需求

| 范围 | 已知可达编译包 manifest tools 下限 | 额外说明 |
|---|---:|---|
| Minis与三个扩展 | 5.9 | 选中Core/Protocol；ApelinKit声明包络另列6.0，不冒称全图已解析 |
| Apelind | 5.9 | 声明包络6.0，外部仍未解析 |
| WorkerEnvironment / WorkerBuild | 6.0 | Formats实际语言模式6 |
| WorkerAgent | 6.1 | ApelinAgent/kwwk真实依赖，保留 |
| WorkerDiagnostics / WorkerLogReader | 5.10 | 声明包络6.0 |
| 完整合并范围 | **6.1** | 不是Swift5.9.2/5.10已可编译声明 |

Runestone只属于上游Apelin UI，本次无可达边，排除其版本误报不删除源码。ApelinAgent则是生产路径，未移除worker或功能。

主应用 `Package.resolved` 在恢复源码中缺失。现存七份锁属于内嵌Apelin；libarchive.xcframework在不同scope有1.0.0与1.0.1两个固定revision，不能擅自合并。源目录、依赖图和版本检查均是源码事实，不等于真实SwiftPM解析、语义编译或ABI验收。

## 复跑与证据

需Python3.11+、clang、ripgrep、shellcheck，以及既有夹具所需工具；这组是当前环境可移植测试，不是iPhone完整构建脚本。

```sh
python3 tools/check-integration.py --output /tmp/minis-check-fresh
python3 tools/minis-compatibility.py --inspect
python3 tools/minis-compatibility.py --inspect --source-scope mainapp
python3 tools/devkit-source-requirements.py --scope all
python3 tools/minis-source-catalog.py --validate-lock
```

输出目录须全新且位于源码树之外。当前末两条应返回exit2，明确显示依赖尚未解析、主锁缺失；报告命令exit0仅表示报告完成。统一回归把这些已知非零项写明为负向门禁，不统计成Swift构建成功。

测试结果与逐文件输入指纹随包存于 `docs/verification/checkpoint2/`；发行目录另有 `TEST-RESULTS.json`、`INDEPENDENT-VERIFICATION.json`、`SOURCE-INPUTS.json`、`SHA256SUMS.txt`。最终实测数量以这些文件为准，不沿用旧数量。

本轮首次统一回归有一次夹具准备异常：生产路由7例中的符号链接创建抛出 `FileNotFoundError`，尚未进入该例C函数检查；随后隔离复跑通过、连续5轮35例通过。第一次独立深目录解包时该准备异常再次出现，未放行该包。用同一生产C库、同一7例、仅把夹具根改为系统短临时路径对照，连续5轮35例通过。故将**测试夹具**改为短系统临时目录，并增加目录/源文件存在、真实符号链接与真实硬链接的前置断言；未改生产路由、未跳过或削弱拒绝链接的检查。没有将该观察当成已定位宿主底层根因或生产代码修复。首次失败报告、原始日志和隔离复跑记录保留在 `docs/verification/checkpoint2-history/`，首次独立失败证据另列文件名。最终检查点在修改后从全新目录完整重跑，并以发行核验结果为准。

## 继续工作的顺序

- 目标手机只读定位真实Swift组件/路径和包状态；找到候选后再测真实启动、SDK17.2 UIKit/SwiftUI导入及完整类型检查。不重复已完成的C族截图测试，不建议升级系统破坏现有越狱。
- 恢复权威主应用锁；若证实上游从未提交该锁，再单独建立经审查的新固定版本集合，明确它不是原锁恢复，不能静默解析范围到新版本。
- 对真实ApelinAgent/kwwk tools6.1、Formats tools6.0语言模式6等选择经验证工具链或进行完整源码/依赖回移；不改单行manifest冒充兼容。
- 完整源码checkout与SwiftPM闭包、binary/macro/plugin设备路线、native依赖、Apple资源编译recipe和产物缓存。
- 完整主应用、三个扩展与六服务/worker编译/链接、签名回读、安装/启动、XPC与Irisin真机验收，以及iOS15运行时移植。

本检查点没有消除上述阻断，`sourceBuildReadyOutOfBox`、`fullIOSApplicationBuilt`、设备安装启动与业务验收仍全部为false。
