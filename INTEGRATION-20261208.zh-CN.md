# Minis × Apelin 本轮源码集成状态

本文件对应 2026-12-08 的实际工作源码；不是全功能真机验收通过声明。用户要求包 ID `com.zengniu.minis.app`、与原版并存，完整合并两款工具的功能。后续继续按 `docs/verification/integration-20261208/apelin-feature-parity.md` 的 103 项逐项复查，不以协议存在代替交互闭环。

## 已实现的源码流程

- 新开发中心：项目列表、全部动态模板目录、参数表单、SDK/工具链、Git/GitHub、软件源、任务历史、原生设置、屏幕调试；旧 JSON 控制台移至高级诊断。
- 项目导航：底部新聊天/新项目菜单、项目快捷切换、最近项目、所有项目分类页和加号；项目数字按静止未读会话数计算。
- 项目与聊天：独立 projectID/目录/显示名，持久聊天归属，草稿冻结、草稿缓存按模型组+项目隔离；助手和定时子任务继承项目；项目删除停止并删除关联聊天。
- 项目文件：真实原生有界文件树、UTF-8 编辑、原内容摘要条件保存、仅创建条件、manifest 身份保持。
- 项目创建：原生 extensionList 动态模板，五类与内建 Empty 回退；稳定模板 ID 保留，不随应用身份改名；原生派生参数默认值保留；Empty 可选仓库导入首条消息。
- 构建安装：检查→摘要确认→原生构建/签名/打包→事件终态→真实产物→安装确认；外部脚本工作区补 manifest、入口脚本字节、解释器、参数摘要及执行前重验。
- 任务：连续 seq 和终态检查、断线恢复、关闭监听不取消远端、任务句柄历史。加载确认单列真实加载标记证据。
- 环境：完整原生 catalog、CLT/Swift 分别灰度及原因、组件选择、SDK 所有源与文件/文件夹导入、transfer inspect/import/export、默认工具链、移除、自检与细项结果。
- Git：全部 23 原生操作，包括作者/安全凭据、GitHub 设备码、租约强推、预览绑定 squash/reset。
- 分发：6 原生操作、创建/关联/更新/解除软件源、产物 SHA 校验、source publish、tag/commit/digest 绑定 Release、软件源二维码卡片。
- 原生终端：mobile PTY、真实交互 FD、归属校验、按序事件输出、控制键、EOF 读源释放；不是 root 通用执行接口。
- 诊断：日志、崩溃原文、dSYM 符号化、加载确认、截图/界面树/结构化元素点击和输入。
- 原生设置：设备密码真实锁解测试、权限偏好、全局及项目指令并发替换保护；指令实际注入下一条消息。Minis 已有模型、技能、记忆设置继续复用。
- 聊天标题：provider·model 行同等 9pt 实时余额；无余额时显示「余额不可用」，复用配额格式和状态语义。
- 文件管理器：原生入口 Fila，`fila://open?path=...&tab=new`。

## 独立安装身份

- App/DEB：`com.zengniu.minis.app`
- 产品：`ZengniuMinis.app/ZengniuMinis`，显示名「增牛Minis」，Swift module 保持 Minis。
- App Group：`group.com.zengniu.minis.app`
- CloudKit：`iCloud.com.zengniu.minis.app`
- Engine：`com.zengniu.minis.devkit`，Mach service `.service`，client entitlement `.client`。
- 独立 launchd、libexec/share、root 状态、mobile 数据、工具链路径；DEB 不安装原 Minis.app 或旧服务文件，也不声明替换原包。
- 原生凭据与 legacy 迁移不读原版服务名；FileProvider 清理只处理新前缀自己的域。
- 内部 `minis://` 资源语义保留；系统外部入口 `zengniu-minis`。

## 云端成功修补合入

采用用户交接中的 run9 基准修补：正确 DevelopmentKit Tests 排除、Go1.25.5/nojsonv2、LLVM/Metal、lipo -archs 验证、CompatibilitySpan arm64 副本、app+engine 产物签名前瘦化、主应用最后签名及签名回读。Workflow 使用 checkout 的本次源码，不暗中下载旧 Release 资产。

历史 run9 成功是旧源码的证据，本次没有发起新 CI，也没有生成实际可安装的新 DEB。

## 已执行验证

入口：`python3 tools/check-development-integration.py`。

最终 19 组检查通过、177 项测试通过。包括原生路由、协议/schema/模型检查、环境余额、真实 llvm-lipo Mach-O 夹具、真实 dpkg-deb 布局夹具、构建与打包控制流。模拟 ldid 测试不证明真实设备签名。

- 运行时身份审计通过，未发现旧运行时命名残留。唯一精确模板身份例外有负向测试：不得借该例外放过旧服务名。
- Git 23/23、分发 6/6 接线检查通过。
- 63 个集成 Swift 文件解析无新增 ERROR；两项 tree-sitter 限制在恢复基线归档中已独立重现，原节点保留在报告，不能称所有文件绝对无解析错误。
- 新增原生 ExternalBuild XCTest 已编写但未执行；其便携模型及源码调用链检查通过不等于执行 Swift helper。

证据：`docs/verification/integration-20261208/final-review/report.json` 及同目录日志。

## 仍需完成的验收与差距

1. 当前环境无 Xcode/Apple SDK，所有新增 Swift 尚未进行完整语义编译；必须运行本源码 workflow，处理真实编译诊断并保留新 run/commit/xcresult。
2. iOS16.1.1 / RootHide 的服务启动、环境安装、实际 tweak 创建→编辑→构建→安装→加载完整链未实机验收；C/Swift 支持仅按原生结果显示，不冒称全部新版工具链兼容。
3. 新 App Group/CloudKit 服务资格、签名安装规则、第三方 OAuth/文档提供商行为、与旧版同时安装/卸载仍待设备验证。
4. 103 项对照清单仍需逐项人工/设备走查。原生通知/引导、日志管理细节、聊天项目选择与恢复、项目图标、部分高级交互的对等程度未全部验收。
5. 原生权限页保留设置与必要确认。屏幕操作固定逐次确认；完全模式不会把此桥改成任意 root shell。缺少原生 wire 的功能不以虚构按钮冒充。
6. 项目聊天映射目前为本机独立偏好存储，不声明已完成多设备同步；旧历史 source catalog 与主 resolver lock 的缺口仍保留。新源码清单只证明包内字节，不证明依赖语义闭包。

本包为完整可接续源码检查点；不应据此称「Apelin 全部功能已真机完成」或「新云编译已成功」。
