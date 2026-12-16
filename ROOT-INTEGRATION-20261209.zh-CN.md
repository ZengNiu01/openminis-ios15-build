# Minis × Apelin 原生 root / Irisin 源码集成（2026-12-09）

本次在现有完整源码上追加原生入口、真实会话审批桥及第三轮编译修复，保留此前所有功能和 round2 修复。交付是源码实现与本地可移植验证，不代表已在 iOS 编译或设备执行成功。未安装、卸载、清理任何设备，未触发远端 CI。

## 使用入口和实际执行链

开发中心手动开启原有 minis-dev 开关后，Minis 工具目录会出现 `apelin_native`。参数是 `tool_title`、`operation`、`json`（JSON 对象字符串）。它与 `minis-dev call` 共用 DevelopmentRuntime、MinisDevRequest 和 XPC dispatch permit；普通开发操作不增加确认。

先调用 `apelin_native(operation: "schema", json: "{}")`，查实际项目 ID 与操作字段。新增操作：

| 操作 | 字段 | 行为 |
|---|---|---|
| apelinAgentOpen | projectID、prompt，选填 provider、model | 打开隔离引擎自己的原生 agent，会话强制 Confirm 与 asksBeforeScreen=true |
| apelinAgentAttach | handle | 读取该调用者自己打开的任务事件及真实 pendingApprovals |
| apelinAgentDecide | handle、approvalID、decision=approve/deny | approve 弹中文完整请求卡；root 额外验证设备所有者；仅一次 |
| apelinAgentAbort | handle | 停止自己打开的原生 agent 当前运行 |
| apelinAgentClose | handle | 关闭自己的原生会话，主机撤销 grants、停止执行组 |

实际链路：Minis 原生工具/CLI → DevelopmentRuntime（已存在 namespace/client 检查）→ DevelopmentAgentSessions（调用者归属）→ `agentOpen` → 原生 apelin-agent worker 的 shell_run → worker 的真实 `approvalRequested` 事件 → `agentAttach` → DevelopmentApprovalGate 中文卡片 → LocalAuthentication → `agentApprove(scope: once)` → AgentWorker pending 检查 → AgentApprovals.relay（ownerVerified）→ worker 通过自己的 socketpair 发 `agentRunCode` → AgentHandler 的 worker/session 检查 → AgentApprovals.authorizeRoot（spec/cwd、live task、单次消费）→ AgentRunCode.run。

App 和 Minis CLI 不能直接调用 agentRunCode；没有新增绕过此检查的 root spawn，没有构造虚假 approvalRequested、task 或 approval ID，没有把 App 冒充为 worker。只对 host 真正返回的事件进行决定；调用者不得传 ownerVerified、scope、mode、asRoot、spec 或 taskID/sessionID。原生 root 授权仍由既有主机和 worker 双重验证。

原生 apelin-agent 使用它自己已配置的 provider/model 和 keychain，不会复制 Minis 模型 API key。若原生 provider 凭据尚未配置、worker 缺失、XPC/entitlement 被拒或引擎未构建，原生错误直接返回；不会展示一个声称已执行的假 root 入口。此方案是复用原生 agent 执行链，并非把 Minis 已选择的 LLM 直接接到 root shell。没有凭据时的精确阻碍是：主机只能从真实 worker 请求记录中核验 root approval，而 App 无权代发 agentRunCode；必须先具备可运行且可认证的原生 agent，会话才可能产生可批准的真实 root 请求。

## 授权和隔离规则

- 中文卡片明确显示 root（uid 0）、会话/任务、原生工具、工作目录、项目目标和具体 argv/脚本全文；同时保留完整原生审批 JSON。超过既有 16 KiB 卡片限额则拒绝，不截断后批准。
- DevelopmentApprovalGate 继续使用前台、30 秒、单待决请求、取消/后台拒绝及 ticket 期限检查；新原生会话审批一律 `requiresEveryTime: true`，不会显示“允许本会话所有请求”，已有 session grant 也不能豁免 root。
- root 中文卡确认后必须经 Face ID、Touch ID 或设备密码；只将 LocalAuthentication 的成功，或与 Apelin 上游一致的明确 `LAError.passcodeNotSet`，认作设备所有者检查通过。取消、锁定、其他错误均不提交 approve，生物识别复用时长为 0。
- 卡片/所有者验证后再次读取 host 事件、检查内容未变化、未解决、ticket/Task 未取消、应用仍前台。已尝试提交的 approvalID 不重发，即使 XPC 结果未知。
- 本地 handle 与捕获的 DevelopmentCaller（chat fs_context+sessionID 或手动开发中心）绑定；不接受调用者指定引擎 session/task。运行时重启后旧 handle 失效，不接管其他会话。每调用者最多16个打开/正在打开会话，预留计数避免并发绕过。
- 按原生事件 seq 连续处理，重复页不复活审批；approvalResolved/终态清除 pending。TaskRegistry.lastSeq 是当前页尾，不是整个日志尾；满1000事件页时审批保守拒绝，要求继续 attach。
- 普通 buildStart、projectFile*、SDK/工具链、项目/Git操作保留此前免桥接确认行为；安装、移除、respring、截图/UI读取/UI操作继续使用既有逐次确认。原生 agent 保持自身 Confirm 策略，不弱化其上游限制；普通项目工作应继续走已有 typed 开发操作。
- 原 service/client identity、entitlement、rootless/RootHide 主机 installRoot、roothide rebasing 与 mobile/root HOME/uid/gid 分离保留。未硬编码 /var/jb 或当前 .jbroot 名；没有 su/sudo 或加载 vroot 的新旁路。

## Irisin CLI 多轮核实

固定上游仓库 https://github.com/Lakr233/Irisin ，提交 `39242846e35fb60740a6fb3a3940dd24bb9769c3`，研究文件及每个原始 Git blob/SHA256 保存在 `docs/verification/root-integration-20261209/irisin-upstream/`，包括 CommandLine.md、ExternalClients.md、IrisinCLI.swift、Context.swift、QueryCommands.swift、ChangeCommands.swift。

Context.load 检查真实 uid/euid 都是0；查询也不允许 mobile 身份。CLI 自身推导 installRoot，按 RootHide/rootless 转换路径，目录数据库只读，避免 root 在 mobile 数据库创建文件。已核实命令形状：search、show、list、install、remove、upgrade、repo、vendor、udid、respring、dpkg-query/dpkg；具体设备版本仍需通过原生 worker 调用设备 `--help` 核实。

schema 提供经过核实的 search/show/list/安装/移除/更新/repo 示例。CLI `--yes` 只免 Irisin 自身非交互问题，并不免 Minis 中文 root 卡。`--dry-run` 仍要求真实 root，也要逐次确认。minis-dev 自身继续拒绝 --yes。

安装已有构建产物优先复用 `installPackage(artifactID,digest)`、install bridge 与 installationList/buildAttach；原链保留 Irisin handshake、capability、descriptor staging、digest/安装记录和包保护检查。直接 CLI 管理走原生 worker/root 审批链，没有重新实现 dpkg。停止 CLI/会话或超时不保证取消已送入 Irisin helper 的事务；必须读取真实事务/安装结果，不得重试安装来猜测是否成功。本次未执行任何 CLI 设备管理命令。

## 第三轮编译修复合并

输入 `/var/minis/attachments/uploads/Minis-Round3-Build-Fixes.zip`，SHA256 `5ab9a371d1d154acdee4560300221b98c922026c1afcd4b2f8c94bd9e63b4d5e`，ZIP CRC 全通过，包内 SHA256SUMS 全通过。六个 original 与当前源码逐字节一致，patch dry-run 无冲突，应用后六文件逐字节匹配 fixed：

1. deps/build_ffmpeg.sh：macOS host clang/SDK/target/link、bin2c 签名/校验/执行探针，保留 iOS target。
2. AgentWidgetBundle.swift：availability helper 显式 return，保留旧 Widget / Live Activity 互斥路径。
3. ContentView.swift：初始加载抽入 @MainActor helper、拆分加载过滤、日志 Substring 转 String，保留通知/分享/快捷动作/崩溃恢复/文件夹逻辑。
4. Support/MacOS27GlassWorkaround.swift：泛型背景使用系统 toolbarBackground，保留版本保护。
5. 主 ApelinAgent ToolRunner.swift：8处 KWWKAI.JSONValue 明确类型。
6. port59 overlay ToolRunner.swift：相同8处明确类型。

此外同步本次改变的 port59 overlaySHA256，记录为用户审查后的新来源调整。保留历史 original inventories，不伪称它们仍与修改后源一致。扩大测试发现历史 Swift59 source assembly 本来已有 `KeychainCredentialSource` namespace、`SessionEventLog` 等差异，导致 verified_sources / production preserved 检查失败；已单独保存日志，不将该离线候选宣称为完整编译通过。现代云端工程的本次六文件是直接源码修复，不依赖该历史候选通过。

历史 logs/reference/fixed evidence 存入 `docs/verification/root-integration-20261209/round3/input/`，未复制到活动 cloud-output。旧依赖 cloud-round3-parts 的工作流没有覆盖现有 CI；现有 Python3.12、Go1.25.5、nojsonv2、Metal provisioning 与诊断保留。增加手动 runner choice `[macos-26, macos-26-intel]`，默认保持 macos-26，Intel 仅作为用户选择的容量替代。未触发任何远端工作流。

输入 README 报告历史成功 run48083188229、提交 bb519b7ea23bceba28e7f03fed539be7469877e1；缺少 run8 完整日志和设备验证，本次没有把该报告当作当前累计源码的编译成功证据。

## 用户运行截图后的导航处理

截图中的 `Navigation destination unavailable` 精确对应旧 MinisLegacyNavigation 的自定义路由兜底。旧 iOS16 路径把值擦成 AnyHashable，目的地又依赖 ViewModifier.body 的同步路由表注册。已把 iOS16+ 改为原生 NavigationStack/NavigationPath 和按真实类型的 navigationDestination；底层值通过打开 Hashable existential 保留 String/SettingsDestination 类型，后退同步外部path，远端会话值链接同步自己的path。无外部path的项目/创建/任务sheet使用原生独立stack并重置继承路由环境。自定义路由表和递归隐藏push只留给iOS15。

对项目详情所有静态入口（文件、配置、指令、Git、分发、终端、SDK、诊断、导入导出、任务）检查保持真实目标；Git列表未发现同步wait，分发产物读取和摘要已经Task.detached处理，未用解除检查来修导航。新增9项源码/路径模型覆盖；无法从截图证明Git/分发卡死必然和会话黑页同因，尚无设备重现/堆栈，因此该部分是导航链修复与本地静态排查，不能宣称四张图均已设备复测消失。

## 新建项目与无反馈等待修复

两个并行只读专项审查报告及候选patch保存在本次验证目录中，统一手工合并，未覆盖root/round3。新建项目初次读取模板误用working，导致取消及interactive dismiss也被锁住最长110秒；现在catalogLoading独立，读取可取消返回，只有实际create锁页并防重。聊天项目菜单先显示可关闭loading，再等待原生刷新；关闭使routeGeneration失效，迟到结果不重弹，读取失败显示真实错误而非误报目标不存在。

模板参数补齐bundleIDList/executableList/architectureMap的JSON解析和camelCase提示。未编辑默认参数仍省略，原生负责默认productName生成；六模板的上游instantiate/schema参考夹具通过（不含实际SDK/编译），不强制把默认值全部提交。非workspace名称限制按模板64字符补齐，错误及创建/刷新阶段置顶并弹中文详情，保留原生message/reason/request_id。No toolchain/No SDK精确原生错误有对应中文说明，未知错误保留全文；非workspace提供真实工具链/SDK查看入口，说明独立Apelin注册不等于Minis隔离环境。没有放宽ProjectStore的默认toolchain、兼容SDK和digest门禁。无设备失败envelope，不能断言所有模板失败都是缺SDK。

创建成功但刷新失败时，以主机ProjectCreate成功响应回填projects并选择身份，防止只构造fallback却不入列表。创建sheet消失后单次回调，嵌套所有项目sheet也在自身消失后发新聊天通知，避免仅凭main.async假定dismiss动画完成。新增10项创建/加载/门禁与生命周期源码模型检查。

## 新诊断截图的证据边界

用户01:27提供的0ee547563be4e31f181965bce0f49f31.png显示pid58532、page home、sheet settings，导航depth1→0后打开设置；约31秒内fp从54→97→207MiB。ResourceSampler定义fp为phys_footprint，vm为virtual_size（包含iSH保留地址空间），gp=-1为guest表忙/未知；gmem0不能证明guest无内存。utility队列采样继续不说明UI线程有响应。截图缺异常线程/exception/jetsam原因，未见进入Git/分发事件，因此仅作为设置阶段资源增长线索，不据此断言泄漏/OOM/死锁或某个具体项目页。iOS16导航去掉运行时路由表/AnyHashable目的地注册后仍需设备复测该时间线。

## 验证范围与缺口

标准入口 `python3 tools/check-development-integration.py` 已通过273项（原229项、25项root控制流模型/源码契约、9项导航契约/路径模型、10项创建流程检查），无失败；26项本地cloud wiring与PBX身份/语法检查也通过。另运行 round2 4项和 round3 8项均通过；root新增检查涵盖取消/后台/超时、设备验证失败、假ID/跨会话、session grant不能替代、重复/并发/重放、卡片期间事件变化、未知提交不重发、既有worker-only及spec/cwd一次性消费和Irisin固定源码证据。

这些是 Python 可移植行为模型、实际C matcher测试、源码/schema/manifest/语法与构建fixture检查；root模型不是实际Swift主机执行，不证明UIKit/LocalAuthentication/XPC真实设备行为。没有 Swift/swiftc 或 Apple SDK，未执行本次累计源码的完整 iOS编译/链接、上游 SessionHost RootRunChecks/DeviceOwnerCheck Swift harness、真实身份验证卡、uid0命令、launchd/entitlement、Irisin handshake/安装/事务或两种 bootstrap 设备验证。源码入口保留原检查并报告实际错误，不输出模拟执行成功。

交付目录独立使用 `/var/minis/shared/minis-apelin/root-integration-20261209/`，旧包不覆盖。全包逐成员校验 CRC、SHA256、Unix mode、文件类型、链接目标及清单集合；独立 SHA256SUMS/VERIFICATION.json 记录新完整ZIP结果。此前 round2 source-fixes/验证证据继续包含，新增 round3 审核、root研究与测试报告一起入包。

## 独立复核后的修正

root实际执行前检查真实uid/euid均为0；root子进程只保留bootstrap/system PATH，不引入mobile工具链。重启桌面连接重试复用同一transactionID。Irisin安装在远程提交前持久化提交意图；回应失联保留submitted用于对账，发outcome_unknown/do_not_retry及原transactionID；先前有不确定投递时不会被后来拒绝覆盖。同包安装/移除未对账时阻止新事务。对于提交意图落盘但尚未实际发送的极端中断，保守保持未决，需核实真实状态后处理，不自动解锁或重新安装。

请求check/local/dispatch均检查Swift任务取消；审批等待取消后关闭卡片；手动UI使用结构化await传播取消。已经入队的远端操作仍报告未知，不宣称能撤销。guest CLI被强制停止是否使其detached请求及时expire尚无设备证据，现有110秒ticket/前台确认仍有效。

为落实手机控制逐次确认，AI/CLI不再直接向任意mobile PTY输入脚本；开发中心手动交互终端保留，AI设备脚本走原生agent审批链。仅按icli关键字匹配覆盖不了变量/分片脚本，故没有把启发式命令扫描作为完整保证。Irisin CLI最低4.7.4与typed安装服务最低4.7.3分开说明。原生agent使用自己的provider凭据，尚未配置时此功能会返回实际错误，需要先完成原生agent认证配置。

独立复核建议已归档；新增6项复核修复模型/源码契约检查通过。273项标准回归、round2的4项及round3的8项分别验证。没有Apple SDK/Swift类型编译或设备操作，原生Swift harness仅更新断言，未执行。最终清单在全部修改后重建，旧SOURCE-MANIFEST保持历史来源。
