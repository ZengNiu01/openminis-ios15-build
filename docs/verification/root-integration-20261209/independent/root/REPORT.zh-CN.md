# root / Irisin 独立审查 C

结论：未发现有证据支持的 P0。建议在交付前修复 C1、C3、C4、C5（P1）；C6 为 P2 失败关闭加固，属于“真实 uid0 未有设备验证”的保证缺口。C2 是已知的 AI/CLI mobile PTY 手机控制确认缺口，按用户“手机控制每次确认”的规则仍应列为 P1，不能宣称已全面覆盖。所有严重度均基于源码控制流；没有实机漏洞验证。

审查保持只读，未修改 mdv、未运行设备命令、安装、卸载、respring 或清理。建议补丁仅写在本审查目录。

## 快照和范围

- 源目录：`/var/minis/workspace/mdv`，没有 `.git`，因此不能提供可靠 HEAD 或逐提交归因。
- 固定快照：2026-12-08T17:21:45.550277Z；673 文件，保存在 `snapshot/`。逐文件 SHA256 见 `snapshot-manifest.json`。
- 清单 SHA256：`48023a34bf9b94283d1d825378f27fe98fdea428f48be48e39e53cb4e26e088a`。
- 路径及行号均指这个快照，主实现正在并行修改。复核时已看到 4 个导航/项目 UI 文件变化；所列 root / Irisin 核心文件尚未变化。最终提交前必须再次检查漂移。
- “上游既有”表示位于已存在的 Apelin 原生实现，且不是 DevelopmentAgentSessions 本轮新增控制流；没有原始 git baseline，无法用提交历史严格证明缺陷的首次引入时间。

## 确定缺陷与最小修法

### C1 / P1：root 子进程 PATH 仍引入 mobile 工具链（原生既有）

`DevKit/Apelin/Apelind/Session/Agent/AgentRunCode.swift:94` 为 root 顶层可执行文件使用 bootstrap 搜索路径，但 `environment:257-277` 在 asRoot 时只改变 HOME，仍调用 `DevelopmentEnvironment.prepared(...).entries(basePath:)`。`DevelopmentEnvironment.swift:105-120` 将 mobile 数据目录登记的 toolchain.binDirectory 插在 PATH 最前面。因此批准 `sh -c ...`、`env ...` 或工具内部再次按 PATH 启动命令时，其解析范围与顶层 invocation 的声明不一致，可能执行 mobile 工具链里的同名文件。

最小修法：asRoot 时直接返回 common + bootstrap-only PATH，不读取 prepared 工具链环境。补丁 `suggested-diffs/C1-root-environment.diff`。同时更新 `Tests/SessionHost/RootRunChecks.swift:452-459` 的旧断言：它现在要求 root/mobile 环境只差 HOME，等于固定了这个问题。应加一个 fake toolchain 在 PATH 中且 root 子进程永不选择它的测试；普通 mobile 环境仍可选工具链。

证据强度：实际源码数据流已核实；仅在审查临时目录用无特权 `/bin/sh` 选择 benign 临时 audit-command 证明 PATH 语义，没有设备或 uid0 执行。

### C3 / P1：respring 重试每次新建 UUID（原生既有）

`InstallBridge.swift:676-678` 把 `UUID()` 写在 withServiceGrace 的重试闭包里；`765-774` 对 unavailable/interrupted 重试。首个 respring 已被 Irisin 接受但响应失联时，第二次用全新事务 ID，不能获得去重，可能执行多次 respring。Irisin ExternalClients 合同 `101-106` 仅保证“相同事务 ID”不重复。

最小修法：闭包外 `let transaction = UUID()`，重试始终传此 ID。补丁 `C3-respring-stable-transaction.diff`。建议 mock 第一次接收后丢响应、第二次成功，断言两次 transaction 相同且后端只执行一次。

证据强度：源码确定；只模拟 UUID 闭包重复求值，无实机 respring。

### C4 / P1：安装提交结果未知被标成普通失败并失去对账资格（原生既有）

`InstallBridge.swift:299-306` 只有收到 submitInstall 回应后才将 staged 改成 submitted；若 Irisin 已收到请求而回应持续失联，catch `364-370` 根据本地 staged 推断 neverSubmitted 并改 failed。`reconcile:700-706` 仅处理 submitted/removing，导致这个真实事务不会再被对账。`install:196-209` 再调用会创建新的 installationID/transactionID；`ManagedPackagePolicy.swift:145-171` 未拦截同包未决事务，存在用户/模型再次安装而重复执行脚本的风险。不是说当前桥会自动再次调用 installPackage，而是对外把“可能已提交”错误表达为失败且允许新事务。

推荐最小失败关闭修法：在远程调用前持久化提交意图（可以暂复用 submitted），失联保留 submitted 与原 transactionID，错误明确 outcome_unknown / do_not_retry；同包 submitted/removing 未对账时拒绝新安装/移除。提供 `C4-install-submit-intent-and-unknown.diff`、`C4-block-install-while-unreconciled.diff` 两份组合草案。原有同 ID submitInstall/removePackage 重投有 Irisin 幂等合同，不应误报为必然重复执行。

2026-12-08T17:38Z 已细化C4草案，无需修改wire协议：InstallServiceError新增本地 definitelyRejected Bool（默认false）；仅Irisin明确 invalidRequest/notPermitted 错误设true，传输失联、不可用、malformedReply、operationFailed、conflict及其他不确定错误保持false。提交前持久化submitted；首次明确拒绝可failed；一旦任意重试出现不确定错误，后续明确拒绝也不能抹掉原未知结果。草案已添加结构化outcome_unknown事件，含do_not_retry和transactionID。需与C4-block-install-while-unreconciled.diff组合评估。

组合草案的边界：复用 submitted 后 host 重启走 status/events，不会自动重新提交。若提交意图已落盘但尚未来得及发出远程请求，Irisin 可返回 notFound，草案选择保持未知并阻止新事务。这是保守失败关闭，不会自动解锁；完整状态机可后续区分明确未发送、明确拒绝、同ID事务不存在和可能执行四种情况。不能只改文案而仍把记录设failed。建议主实现编译确认异步闭包捕获两个局部Bool的Swift并发检查；补丁仅已通过文本定位检查。

### C5 / P1：取消没有进入统一派发许可（Minis 新桥接）

`MinisDevBridge.swift:50-69` 的 validateLocked/dispatch 只检查 ended、deadline、开关及 caller，没有检查 Swift Task cancellation；`DevelopmentRuntime.swift:180-184` 在普通 install/control 卡片 await 后只 ticket.check，再 send。因此调用 Task 在卡片或连接等待期间被取消，后续点确认或连接恢复仍可提交操作。`DevelopmentApprovalGate.swift:78-89` 没有 cancellation handler，取消后卡片可留至30秒。CLI bridge 还是 Task.detached，停止 guest 命令是否调用 ticket.expire 需另外确认，不能假定其会传播 Swift Task 取消。

最小修法：validateLocked 第一行加 `try Task.checkCancellation()`，统一挡住 direct call、local I/O、XPC enqueue。补丁 `C5-cancellation-dispatch-fence.diff`。这可修复有 Task 取消信号的路径；根本完成还需将 UI/CLI Stop 接 ticket.cancel/expire，且 gate 用 cancellation handler 主动结束卡片，区分已提交结果未知。root Decide 在 `DevelopmentAgentSessions.swift:146` 已有最终 Task.checkCancellation，所以此发现不能表述为“已证明 root Decide 取消后一定执行”。建议 mock 暂停连接/确认，取消 Task 后释放 await，断言 enqueue 次数0。

### C6 / P2：root 仅继承 host 身份，缺少实际 uid/euid0 的前置断言（原生既有加固）

launchd plist `Packaging/com.zengniu.minis.devkitd.plist:23-24` 指定 root；SessionLink.swift:79-84 以 identity:nil 继承；AgentRunCode.swift:204-229 将 .root 变为 asMobile:false，`366-373` 跳过 mobile 降权，而没有显式提权。这在正确 launchd root host 下确实会以 root 执行，不是 Linux/proot 假 uid；但 `Apelind/main.swift` 只查自身路径，root runner 未检查真实 uid/euid，非标准启动可能以 mobile 执行却仍显示“root（uid 0）”。不能因 root 枚举名就声称设备已达到 uid0。

建议 `AgentRunCode.run` 在 identity==root 时 guard getuid()==0 && geteuid()==0，否则 denied；补丁 `C6-require-real-root.diff`。这不是提权实现，也不能代替 RootHide/rootless 各一次真实 id/uid 检验。现有 RootRunChecks 在非root host上直接 `.root` 执行的用例须改为非root时断言 denied。

### C2 / 已知 P1：AI/CLI mobile PTY 可绕过手机控制确认（Minis 暴露既有 PTY）

`DevelopmentOperations+Coverage.swift:69` 暴露 ptyOpen.initialInput；`DevelopmentRuntime.swift:70-76` terminalInput 直接写通道；`DevelopmentOperations.swift:62-67` 不要求 ptyOpen 审批。`TerminalHost.swift:129-131` 把 initialInput 写给 mobile shell。`ScreenConsent` 只在 agentRunCode/原生 screen 操作路径运行，不检查这些 PTY 输入。mobile 身份不会阻止 `icli` 打开 App、URL 或执行允许的屏幕操作。

可复用 `ScreenConsent.program(in:)` 对 initialInput、terminalInput 中显式 icli/uiopen/uishoot 逐次确认，展示整个输入及所属 terminal。这只是启发式：PTY 可以拆包、shell 可用变量或脚本文件组合命令，ScreenConsent 自己也在 Operations/ScreenConsent.swift:58-59 承认文本换写可绕过。不可把这种匹配宣称为可靠全覆盖。

若交付声明必须满足“手机控制每次确认”，最小可靠收口是将原始 PTY 的 AI/CLI 输入限制为手动 UI，AI 使用强制审批的原生 agent 链。提供 `C2-conservative-CLI-PTY-closure.diff` 供选择，会减少 AI 终端能力，未擅自应用。不要仅给 terminalInput 加一次确认就宣称流式后续输入都受具体命令绑定。

## 已通过源码核对的主链

1. Minis 新桥只接管自己按 caller 打开的 handle；闭集字段拒绝 mode/spec/asRoot/ownerVerified/sessionID/taskID，强制 confirm 与 asksBeforeScreen。DevelopmentAgentSessions.swift:40-45、79-81。
2. 审批来自 agentAttach 的真实 worker approvalRequested；单调事件游标、分页满1000时失败关闭；卡片前后刷新并比较完整 payload；root 卡包含会话/任务/项目、cwd、argv边界或完整脚本；强制 requiresEveryTime。见同文件:107-159、163-181、188-210。
3. LA 用 deviceOwnerAuthentication、reuseDuration=0；失败/取消拒绝，仅精确 passcodeNotSet 按上游政策放行。不是任何 canEvaluatePolicy 失败都放行。DevelopmentRootOwnerCheck.swift:11-24。
4. 主机 AgentHandler.swift:570-576 只允许 own worker/session 发 agentRunCode；AgentApprovals.swift:257-280 检查 live task、rootCommand/spec、cwd、单次 consume；普通/session grant 不替代 root 授权。Screen 特例也匹配 rootCommand/cwd。worker AgentWorker.swift:417-424 检查真正 pending ID。
5. 拒绝不会转为 approve；卡片超时/后台拒绝不提交 approve。attempted 在实际 agentApprove await 前写入，未知回应不会自动重发同 approvalID。事件最终状态与真实运行结果仍需 attach。
6. root/普通开发路径保留原生 canonical 项目 cwd、bootstrap installRoot、RootHide 识别和 mobile 降权，不硬编码当前 .jbroot；普通 typed 文件、构建免额外桥接确认，显式屏幕/安装/移除/respring 要逐次确认。C1/C2 是上述保证的具体边界例外。

## Irisin 真实接线核对

固定上游：Lakr233/Irisin commit `39242846e35fb60740a6fb3a3940dd24bb9769c3`。原工程6份证据的 SHA256 和 Git blob SHA 已复算一致；本次通过 GitHub API 补采 Output.swift、Transaction/Pipeline.swift、Transaction/Runner.swift、IrisinDaemon/PeerAuthenticator.swift 并校验 blob。补采来源见 `irisin-extra-provenance.json`。

- CLI 从 4.7.4 才有，位于 `<installRoot>/usr/bin/irisin-cli`；不是 App URL scheme，也不是 Minis 捆绑工具。原生 XPC install bridge 最低4.7.3 与 CLI 最低4.7.4 必须分开。只装4.7.3时不能承诺 CLI 可用。
- AgentRunCode root 顶层 PATH 包含 bootstrap usr/bin，故按名字有真实解析通道；未在设备核实该文件存在、可执行、签名/依赖可加载或版本。必须在设备先获批读取真实 --help，不能凭 schema 工具名判可用。
- Context.swift:21-27 检查 getuid/geteuid 都0、程序位于正确安装位置；RootHide 的 userPath 将 `/x` 当 bootstrap `/x`，`/rootfs/x` 当系统路径；原生不加载vroot。跨 API 传绝对物理路径给 CLI 要注意其再次转换，优先相对项目路径或明确 shell 路径。
- search/show/list/repo list，以及 install/remove/upgrade、--json、--yes/-y、--dry-run、--repository、--bootstrap-install 均有固定 Swift 参数定义；schema列出的主要命令形状正确。--yes 仅跳过 Irisin 自身问题，不代替 root 卡。查询和dry-run同样走 Context.load。
- `Output.swift:42-67`：非root77，位置错/不可用/拒绝1，事务返回helper非零状态；文档规定用法错误2。JSON错误为 `{error:...}`，stderr仍有文字；成功任务必须核对最终 exit，不可只拿到 session/task handle 就算安装成功。
- Typed 安装实际经过 InstallHandler → InstallBridge staging/digest → IrisinInstallService → vendored IrisinExternalClient submitInstall/removePackage/status/events；有 root/capability/同installRoot握手、descriptor传包、事务ID和任务回执。没有仅空壳入口。C3/C4 为其真实状态机缺陷。
- CLI 使用另一路 Runner→DaemonLink→helper，输出 JSONL 事务事件与exit，不产生 Minis InstallationRecord；不能用 installationList 断定 CLI 任意安装包的最终状态。CLI已提交后停止不保证helper停止，日志 `<installRoot>/var/log/irisin-install.log` 和真实包状态才可对账。
- CLI Runner.swift:42-57 自己也有启动失败重试；本次只核对其代码，未审计 DaemonLink 的投递与去重，不能宣称 CLI 内部绝无未知结果重投。新 Minis 外层没有自动重发同审批的代码。

## 实际验证

- `PYTHONDONTWRITEBYTECODE=1 python3 mdv/src/ios/DevelopmentKit/Tests/test_root_authorization.py`：25/25 PASS，输出 `existing-root-tests.log`。
- `test_external_approval.py`：6/6 PASS，输出 `existing-external-tests.log`。
- `verify_findings.py`：6项源码条件/隔离语义演示通过，输出 `verification.json`；这些不是 Swift integration tests，也不是设备测试。
- 没有 swift/swiftc、Apple SDK；未编译补丁，未运行 XPC/LA/launchd、RootRunChecks Swift harness、真实 uid0 或 Irisin 设备操作。建议diff是给主实现统一合入的草案，合入后需编译和相应回归测试。

关键源 SHA256：

```
ef0fe435e803f79461d58f48951a339457ba71153a2c148929afa33663a50ff9  AgentRunCode.swift
672c5953dc010c69531f1182f15a9e36cef627412de6209f21477806d0789751  InstallBridge.swift
f8df4b3a10f386a7e0e636c4e12d429476ec0afe94b813d19e9958e7563aa6cb  ManagedPackagePolicy.swift
06414e08abf5c4303be22923da3572cdd4cce764ed406524b6fa069ec3aa690b  DevelopmentAgentSessions.swift
6d4933e0d04a690108e58ede2fe3c27a5f5cdac7bdd1d41ae3e8ed4b150a35d7  DevelopmentRuntime.swift
87931a619933ef9320b3640f0c8f0edf4e6378633b861a98491b9e4c8900649c  MinisDevBridge.swift
```

补丁定位检查：7份建议diff分别执行 `git apply --check --unsafe-paths --directory=<review>/snapshot` 全部通过；仅验证文本可定位，未应用补丁、未编译。最终漂移复核仍仅4个导航/项目UI文件，root/Irisin所列核心文件与审查快照一致。

## 17:40Z 收尾复核更新（优先于上文初始快照状态）

主实现已修改mdv，本审查未写入mdv。当前源码读取确认：C1 已在AgentRunCode.environment的asRoot分支提前return common+bootstrap PATH；C6 已在AgentRunCode.run要求真实getuid/geteuid0；C3 已将respring UUID移到重试闭包外。MinisDevBridge.check/dispatch/local也已加入Task.checkCancellation，C5核心派发栅栏已修。以上为源码复核通过，不等于Swift编译/设备验证通过。

cancel-before-approve精确结论：DevelopmentAgentSessions:146 的原检查之后仍有await isForeground:148，接着service.agentApprove内部DaemonClient.call:54还可能await connection，故旧源码存在“检查通过后，在后续await期间取消，再enqueue”的窗口。当前MinisDevBridge.dispatch在实际enqueue前同步Task.checkCancellation且无await，已覆盖这两个窗口，无需仅在agentApprove前再重复加检查。approve调用仍继承同一Task的取消状态，DaemonClient在connection await后通过permit.dispatch执行，符合取消先发生则不enqueue的源码要求。此结论为源码时序核对，没有Swift取消注入实测。取消发生在enqueue之后仍属已提交未知结果，不可承诺安全取消。

C5尚余边界：gate取消时立即dismiss和CLI detached/guest停止是否显式expire，未验证；它们应标记为UI/取消信号传播边界，不能说派发栅栏已自动解决所有guest停止情况。

C4细化diff覆盖3个原生文件：InstallService.swift仅加本地definitelyRejected字段，IrisinInstallService.swift仅映射invalidRequest/notPermitted为明确拒绝，InstallBridge.swift持久化提交意图、保留先前ambiguous标记、发结构化outcome_unknown事件。不会修改远端协议。再次git apply --check在固定snapshot通过；C4待主实现统一合入，C1/C3/C6历史diff无需重复应用。不要运行旧make_suggestions.py覆盖细化C4；如需重生成，最后运行make_c4_refined.py。
