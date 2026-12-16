# RootHide Swift 5.9.2：下一步设备验收

## 当前准确状态

- 整体进度继续记 **50%**。保留 Minis 原功能、合入 Apelin 开发能力、最终只交源码的目标不变。
- 设备仍按已提供的 iPhone13 Pro Max / iOS16.1.1 记录；用户后续明确要求 RootHide 安装包。具体 bootstrap 版本尚无新设备输出。
- Swift5.7.2 启动成功、与 SDK17.2 SwiftUI 模块版本不匹配，来自上一会话对用户截图的解释。本轮未重读原截图，不冒认新的真机测试。
- RootHide Swift5.9.2 原包已在上一会话下载并验 SHA；本轮恢复了工具记录，未重新下载、重验或安装该包。它与普通 `/var/jb` rootless 原包分开记录。完整机器可读信息见 `Packaging/MinisDevKit/swift-ios16-candidate.json`。
- Swift5.9.2 在你的设备上能否启动/导入 SDK，仍待结果。完整依赖包含 tools6.0/6.1 和语言模式6 的已知阻断；5.9.2 探针通过也不消除这些阻断。

## 运行方法

先完成 RootHide 版 Swift5.9.2 及其依赖安装，再把 `probe-swift592.sh` 导入 Apelin 项目。选择已安装的 **iPhoneOS17.2 SDK**，在 Apelin 原生 iOS 项目终端运行；不要在 Minis Alpine/iSH 中运行。

若脚本位于项目根目录：

```sh
sh ./probe-swift592.sh
```

若使用完整源码项目：

```sh
sh tools/probe-swift592.sh
```

脚本不需要 Python、make 或 git。自动查找顺序是：版本化 PATH 命令、显式项目工具链目录、原生 shell 可见的标准 LLVM16 目录、通用 PATH 命令；发现的编译器必须报告恰好5.9.2。没有候选时，使用脚本的 `--swiftc` 参数传入已安装编译器的绝对路径；SDKROOT 未设置时，以 `--sdk` 传入 Apelin 中已选 SDK 的绝对路径。用 `sh ./probe-swift592.sh --help` 查看参数格式。不扫描手机文件，不安装/注册工具链，不把 RootHide 路径改写为 `/var/jb`。

脚本会真实执行编译器的 `--version` 和一次 Swift `-typecheck`。只在新临时目录生成一个含 Foundation/UIKit/SwiftUI 的样本及模块缓存，并清理；不生成应用、不链接、不签名、不安装，也不重复 Objective-C 检查。它报告实际 SDK 路径，不解析 SDK 版本元数据；请在 Apelin 先确认17.2。

## 回传结果

复制**完整终端输出**，不只截最后一行。关键字段：

- `device`：真实 iPhone/iPad 型号标识；非 iOS Darwin 环境会停止。
- `compiler`、`swiftc_version_exit`：实际执行路径与启动状态。
- `sdk_path`、`swiftui_typecheck_exit`：实际 SDK 和最小 SwiftUI 导入结果。
- `result`：失败停在哪一阶段；成功为 `selected_sdk_typecheck_passed`。
- `full_minis_build_verified=false`：始终保留，表示本探针未进行完整工程构建。

若尚未安装5.9.2，或安装器报告缺依赖，先回传安装器的具体输出；探针本身不处理安装问题。无需再次运行已完成的 Swift5.7.2 或 Objective-C 测试。

## 本轮主机测试范围

`tools/probe-tests/` 使用假设备、假编译器和假 SDK 目录，仅测试 shell 的路径选择、参数、版本门禁、错误传播、非 iOS 宿主拦截和临时清理，包括终止信号。它们不等于 Swift 编译、Apple SDK 语义检查或 RootHide 设备验收。统一测试入口是 `tools/check-integration.py`。
