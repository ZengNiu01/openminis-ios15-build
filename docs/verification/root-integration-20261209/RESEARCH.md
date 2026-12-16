# 原生执行链核实记录

1. App 原生入口的传输为 `DevelopmentRuntime.send` → `ApelinService.sendUntyped` → `DaemonClient.call`，最终 enqueue 必须经过当前 `MinisDevCall.current` 的 `MinisDevRequest.dispatch`。服务名、client entitlement、bundle 与允许路径保持 com.zengniu 隔离身份。新增会话桥进入前先通过同一 send(.hello) namespace 检查，桥接后所有调用继续在同一 TaskLocal permit 中。
2. `Apelind/Dispatch/AgentHandler.swift:runCode` 明确要求 `.worker(.agent, instance)` 且 instance==run.sessionID；所以不能在开发白名单加入 AgentRunCodeRequest 便声称 root 可用。App 调用该操作会 denied。本次不改变这个限制。
3. `AgentApprovals.relay` 从 TaskRegistry.lastEvent 读取 session 自己记录的 approvalRequested；rootCommand 要求 ownerVerified，worker AgentWorker.approve 另外查 pendingApprovals。通过之后主机才记录授权；forward失败会回滚。不是以客户端传的 command/spec 为审批依据。
4. `AgentApprovals.authorizeRoot` 查 live task；原生 Full 模式有例外，但新桥强制 Confirm，不提供任何 mode 更新/agentPrompt入口。Confirm 下只能 RunCodeApproval.user；rootCommand 的 RunCodeSpec 和规范化workingDirectory必须完全一致，consume只能成功一次。普通command和session grant均不能当root授权。原生 ScreenConsent 的 root命令也要求对应rootCommand并消费一次。
5. `AgentRunCode.run` 复用原生spawn，mobile分支设uid/gid/groups501、root分支由已通过主机判定的identity选择；使用原本HOME、installRoot、工具路径和工作目录检查、输出上限、进程组与超时。新代码没有exec/system/su/sudo的旁路。
6. `TaskRegistry.attach` 每页最多1000，lastSeq取当前batch.last而非record.lastSeq；finished要终态且送完。新桥以seq连续处理、幂等去重，满页不得立即批准，防止页后隐藏approvalResolved；确认后再读一次并比对payload，最终worker仍会拒已解决请求。
7. 卡片复用 DevelopmentApprovalGate；requiresEveryTime=true既不走allowsSession shortcut也不提供sessionAction。中文显示确切argv参数边界/脚本全文与完整事件（不截断），16KiB限额原样拒绝超长payload。之后使用和上游DeviceOwnerCheck一致的LocalAuthentication规则，再检ticket、Task cancellation和前台。
8. 未知XPC结果会由既有ticket记录为outcome_unknown；新桥同时把approvalID记attempted，不自动重发。开会话和停止会话也不重试。仅打开的handle归属当前DevelopmentCaller，App自己的manualUser与每个chat(context,sid)保持隔离。
9. Irisin官方repo默认分支main-4.0，固定commit39242846e35fb60740a6fb3a3940dd24bb9769c3。Context.load同时要求getuid/geteuid0，文档明确CLI helper事务可以在CLI被杀后继续。`--yes`不是root授权，`--dry-run`仍要root。原有install bridge IrisinExternalClient由root host发起，>=4.7.3 admission、capabilities/receipt/digest与路径隔离保持。
10. 实际能力的前置阻碍：原生Apelin agent依赖自身provider凭据/worker/source build闭包，不等于当前Minis LLM；不伪造授权来避开该依赖。无凭据或XPC/服务缺失会返回真实错误。本环境没有Swift编译器/Apple SDK，也不允许设备安装/执行或远端CI，因此无法宣称uid0命令或卡片设备验证已成功。
11. 第三轮修复六个original都精确匹配当前源码，因此只应用source-fixes.patch；没有整包覆盖。官方输入SHA256SUMS和CRC通过。历史成功声明只作为输入README报告保存，未独立验证run8。
12. 扩大历史Swift59 source audit发现已有inventory不匹配（Credentials/KeychainCredentialSource.swift）与production overlay差异（Persistence/SessionEventLog.swift）；本次仅同步改变的ToolRunner overlay哈希，未重置/伪造原始源清单使测试变绿。失败完整日志一并保留，现代云端累计源码仍未本地Xcode编译。

这是源码研究证据，不是原生Swift控制流运行或真实设备验证。
