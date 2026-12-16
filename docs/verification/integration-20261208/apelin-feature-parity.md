# Apelin 0.4.12 → Minis：产品交互与原生功能逐项对照

## 0. 依据、术语与接入边界

- 唯一参考：`Apelin-768c3a2839db2c2a87759e1b768a3d2e17efc4f3.tar.gz`，解压于 `/var/minis/workspace/apelin-reference`。`Configuration/Version.xcconfig:8–9` 确认为 **0.4.12 (45)**；`Configuration/Base.xcconfig:13` 部署目标为 **iOS 16.0**。
- 本文是多轮静态源码核查：页面 → `ApelinService`/协议 → dispatch/worker/service；不是设备实测。未读取用户账号配置，不记录密码、token、实际 provider 名。最初研究阶段未改动或依赖主工程；随后按父任务追加授权，仅新增独占 Git/Distribution UI 文件，见末节。
- 表内文件路径均相对于参考源码根。简写：`UI/`=`Apelin/Interface/`；`P/`=`Packages/ApelinKit/Sources/ApelinProtocol/Operations/`；`E/`=`Packages/ApelinKit/Sources/ApelinEnvironment/`；`Core/`=`Packages/ApelinKit/Sources/ApelinCore/`；`Proj/`=`Packages/ApelinKit/Sources/ApelinProject/`；`Build/`=`Packages/ApelinKit/Sources/ApelinBuild/`；`Agent/`=`Packages/ApelinAgent/Sources/ApelinAgent/`。行号对应上述 tar，不能套用到移植后的文件。
- **有-UI**：原生有可见页面/动作；**有-协议/工具**：原生确有实现，但不能据此虚构一个原 UI 页面；**无**：该版本无对应页面或 wire 操作。表中“Minis接点”是建议的逻辑模块，不声称主工程已有这些 API。
- 建议保持 `UI → NativeFacade → 原 AppOperation → daemon/worker → TaskHandle/events/result` 单一链路。源目录、下载可用性、运行结果、错误码以原生响应为准；不以内置演示列表、计时器、网页 localStorage 代替。

### 必须先纠正的六个语义

1. 项目菜单中 `项目名 - N` 的 **N 是已停止工作且仍未读的会话数**，不是项目总数、会话总数、文件数或消息数；More Projects 是其子项未读数之和。`ChatUnread.swift:20–91`。
2. **project ≠ chat ≠ agent session**：项目是 `Projects/<稳定目录名>/` + manifest 中 `projectID`；一个项目有多条 chat，每条 chat 有自己的记录/草稿/会话；General Chat 的 `projectName=nil`，工作目录为 `Temporary/<chat UUID>/`。项目显示名可改，目录身份不改。
3. 新项目成功后并非只增加列表项：关闭创建页 → 选中新项目 → 创建/复用该项目未触碰的新聊天 → 选中显示；可选仓库地址会成为首条代理导入请求。切换已有项目则选最新交互的聊天，空项目显示未选中，不自动产生聊天。
4. 原界面顶部 `+` 才展开 **New Chat / New Project**；底部 **New Chat 是直接动作**。若 Minis 要让“新建聊天”也能展开，两入口应共用同一 action list，但这是布局适配，不是原生底部本就有菜单。
5. 新建页真实表单仅有 **名称、模板单选、仅 Empty 模板出现的可选 HTTPS 仓库地址、Create**。模板协议虽暴露参数，原 UI **没有** bundleID、SDK、架构等高级参数编辑表单。
6. 会话菜单的原文件管理器是 **Fila**（`fila://open?path=…&tab=new`），不是 Filza。终端是 `ighostvt://new?directory=…`。不可把 Filza 的 URL scheme 写成“原生已有”。

## 1. 主界面、项目切换、创建与数据关系

| 原页面/入口 | 原文件与关键行 | 真实底层操作/持久数据 | iOS16或bootstrap限制 | 建议Minis接点 | 验收用例 |
|---|---|---|---|---|---|
| N01 侧栏/详情布局 | `UI/Root/RootInterfaceController.swift`；`UI/Root/SidebarController.swift:5–17,240–273` | 宽屏主从列、窄屏抽屉；底栏 New Chat/Projects/Settings；选择回调区分用户点击与被动切换 | iOS26玻璃样式须回退iOS16，不改交互语义 | Shell/Sidebar/DetailNavigator | 窄屏点击会话收抽屉；后台刷新不误关抽屉 |
| N02 顶部+；底部New Chat | `UI/Root/SidebarController.swift:125–173,357–371`；`UI/Chats/ChatRuntime.swift:158–189` | +展开New Chat/New Project；New Chat按当前项目创建，优先复用未触碰会话，避免空行堆积 | 无编译环境也可新聊天 | SharedNewActions / ChatRuntime.newChat | 连点New Chat不产生多个空白会话；General Chat不归到项目 |
| N03 底部项目菜单 | `UI/Root/SidebarController.swift:461–507`；`UI/Root/ProjectMenuOrder.swift:3–54` | General Chat、最近5个项目（另保留当前项目）、More Projects、All Projects；按创建/用户最近交互排序，当前项勾选 | 不是固定枚举，不按AI输出刷新排序 | ProjectMenu + ProjectCatalog | 7项目时有More；旧项目当前选中仍可见；输出流不乱序 |
| N04 项目后数字/黄点 | `UI/Chats/ChatUnread.swift:20–91`；`UI/Chats/ChatSummary.swift:22–30` | `showsUnread = isUnread && !isWorking`；看见/发消息即已读；工作中显示spinner；回复/错误/审批/非主动停止的结束可置未读 | 必须以实时会话状态计算，不持久化派生计数 | UnreadStore / menu derived state | 2条未读静止+1条未读工作中显示2；打开一条后变1 |
| N05 切换项目与恢复选择 | `UI/Root/SidebarController.swift:35–44,71–93,514–538` | `chat.selectedProject`保存目录名；切换选该项目最新聊天；同项目不重置选择；启动读取保存项目 | 消失目录退回General Chat | ProjectSelectionStore | 空项目切入不自动建chat；重启恢复；切换后聊天不串项目 |
| N06 All Projects… | `UI/Projects/ProjectPickerController.swift:26–80,99–164,179–241` | 按5类分组、当前勾选；右上+打开New Project；点击关闭sheet后切项目；长按Rename Project/Delete，滑删需确认 | 删除是永久文件+聊天删除，不是“取消收藏” | ProjectPicker / ProjectLifecycle | 从All Projects的+创建后直接选中新项目；取消删除零副作用 |
| N07 项目目录、身份与图标 | `UI/Projects/ProjectSummary.swift:8–78,82–165`；`Proj/Project/ProjectStore.swift:8–58` | 安全扫描Projects下有projectID的manifest；显示名/稳定目录名/UUID分开；未知kind归workspace；可读`apelin-icon.png` | realpath/直接子目录检查；不能任意跨目录 | Native project list adapter | 同显示名不同目录不冲突；符号链接越界不出现；坏manifest不伪造项目 |
| N08 项目与聊天持久化/删除 | `UI/Chats/ChatSummary.swift:4–33,82–105`；`UI/Chats/ChatStore.swift:252–349`；`UI/Chats/ChatRuntime.swift:196–241` | ChatSummary.projectName关联稳定目录；每chat独立ChatStore记录；删chat关闭session/删历史，General Chat另删临时目录；删project先停止其会话并清文件/记录 | 不得只移除前端数组；项目删失败不得假成功 | ChatStore + ProjectLifecycle | 同项目两chat共享文件但不共享消息；删一chat不删项目；删项目两chat都消失 |
| N09 新建页名称 | `UI/Projects/NewProjectController.swift:41–57,114–182,287–337`；`ProjectCreationDraft.swift:13–59` | 24种水果名占位并避重；留空使用建议且autoName=true；人工输入即锁定人工命名，清空再恢复自动命名；名称由ProjectName校验 | 不需要联网生成名字；冲突由原生最终裁决 | ProjectCreationDraft | 空名可创建；手工输入等于占位仍属人工名；并发同名冲突只保留一个 |
| N10 新建页模板列表/选择 | `UI/Projects/NewProjectController.swift:162–226`；`UI/Projects/ProjectSummary.swift:67–78` | `extensionList`；只取无problems扩展并按templateID去重；分组Workspace/App/Tweak/CLI/Preferences；优先传入模板、已有选中、workspace、首项；目录失败保留内建Empty | 不凭iOS版本删模板；可创建与可构建分开，以原生创建错误说明依赖 | TemplateCatalog + NewProject | 目录失败Empty仍可用；异常扩展不可选；传入模板不存在正确回退 |
| N11 Empty的仓库选项 | `UI/Projects/NewProjectController.swift:229–244,316–350` | 仅`wiki.qaq.apelin.workspace/empty`显示地址；HTTPS+host且无user/password；先projectCreate，成功后首条消息要求`git_clone`并识别构建方法 | 不是Create同步完成clone；代理不可用应保留已建项目并显示发送错误 | createProject then selectedChat.send | HTTP/含凭据URL被拒绝；换非Empty模板地址不发送；创建成功即选项目 |
| N12 创建请求/原子落盘/成功选择 | `P/Project.swift:93–108`；`Build/Worker/BuildWorker.swift:198–220`；`Proj/Project/ProjectStore.swift:66–96,116–220`；`UI/Root/SidebarController.swift:541–573` | UI发送templateID/name/automaticallyName，values默认空；staging原子rename；生成projectID/manifest；Git main无提交；通知目录变化；openCreatedProject再startNewChat | 创建中不可编辑/关闭/重复提交；非workspace缺工具链/SDK会原生拒绝 | ProjectCreate native call + selection transaction | 注入创建失败不留半项目；成功后右栏是新项目chat，不是旧chat |
| N13 项目显示名重命名 | `UI/Projects/ProjectActions.swift:100–130`；`P/Project.swift:111–133` | `projectRename(projectID,displayName)`改manifest显示名，不改文件夹、构建参数和聊天关联；人工命名停止自动覆盖 | 无需重命名路径/移动文件 | ProjectRename | 重命名后旧chat、Git remote、SDK绑定仍可用 |

## 2. 新建项目的完整类型、模板与参数边界

标准发行目录共 **5种kind、7个模板**（内建Empty + 四个开发扩展的6个模板）。运行时仍须读取`extensionList`，不能把7项当永远完整的硬编码列表。模板路径前缀`Ext/`在本节指`Extensions/Development/`。

所有非Empty模板共同的manifest参数：`productName: identifier, required=true`；`displayName: string,maxLength=64`；`summary: string,maxLength=200,default="Built on this device with Apelin."`；`author: string,maxLength=64,default="Apelin User"`。**这些是原生参数，不是原新建页可编辑控件**。

| 原页面/入口 | 原文件与关键行 | 真实底层操作/持久数据 | iOS16或bootstrap限制 | 建议Minis接点 | 验收用例 |
|---|---|---|---|---|---|
| T01 Workspace / Empty | `Build/Worker/BuildWorker.swift:115–134,198–200`；`Proj/Project/ProjectStore.swift:66–96` | ID=`wiki.qaq.apelin.workspace/empty`；仅身份manifest，kind=workspace/buildSystem=external，无虚构SDK/构建配方；Git main无提交 | 不需SDK或toolchain，不能据此宣称能打包 | 原生内建模板保底 | 清空环境后仍可创建，Distribute无脚本时禁用 |
| T02 App / UIKit App (Objective-C) | `Ext/wiki.qaq.apelin.dev.app/manifest.json:27–55` | ID后缀`uikit-objc`；productName默认ApelinApp，displayName默认Apelin App；生成UIKit app源码和包描述 | c-family；Foundation/UIKit；rootless arm64/arm64e、roothide arm64e；运行依赖uikittools | Native templateCreate | 不传values使用默认/派生值，产物为App而非空目录 |
| T03 App / UIKit App (Swift) | 同manifest`:56–85` | 后缀`uikit-swift`；同上名称参数，Swift源码 | c-family+已验证Swift组件；不能因显示模板就强行允许构建 | 原生报错/环境建议 | 无Swift环境创建/检查返回真实错误，不假编译成功 |
| T04 Tweak / Objective-C Tweak | `Ext/wiki.qaq.apelin.dev.tweak/manifest.json:13–25,54–113` | 后缀`objc-hook`；ApelinTweak/Apelin Tweak；额外`filterBundles:bundleIDList`默认`[com.apple.springboard]`，注入过滤与dylib | c-family；Foundation/UIKit；依赖mobilesubstrate；架构同T02 | Tweak template + native package pipeline | filter值通过协议正确渲染；默认不冒充“全进程注入” |
| T05 Command-Line Tool (C) | `Ext/wiki.qaq.apelin.dev.cli/manifest.json:27–48` | 后缀`c`；productName默认apelinhello，displayName默认Apelin Hello；标准help/version和退出码 | c-family；模板声明Foundation；安装在bootstrap的/usr/bin；架构同T02 | CLI template | 产品名随项目派生，两个项目不安装同一默认文件 |
| T06 Command-Line Tool (Objective-C) | 同manifest`:49–69` | 后缀`objc`；名称默认同T05，Foundation命令行实现 | 同T05 | CLI template | 运行参数和生成main.m符合模板 |
| T07 Preference Bundle (Objective-C) | `Ext/wiki.qaq.apelin.dev.preferences/manifest.json:13–25,54–82` | 后缀`objc-bundle`；ApelinSettings/Apelin Settings；生成设置bundle/specifier/PreferenceLoader入口 | c-family；Foundation/UIKit；依赖preferenceloader；架构同T02 | Preferences template | 原生生成bundle，不误当普通App |
| T08 协议级高级参数（原UI无） | `P/Project.swift:40–51,93–108`；`Proj/Project/ProjectStore.swift:109–210` | values支持模板参数及类型表；内建bundleID/packageID默认`local.apelin.<slug>`、deploymentTarget=16.0、按bootstrap架构、toolchain/sdk ID及digest；productName优先从项目名转合法标识符；保留字段不可覆盖 | 默认工具链+其可读的最新SDK，缺失原生拒绝；**不能添加未经支持的参数** | 如做“高级”须标注Minis新增，直接传原values并回显原生校验 | 未知参数/保留身份参数被拒；SDK不兼容不自动乱改绑定 |
| T09 Settings→Templates | `UI/Projects/TemplatesController.swift:42–103` | 有-UI，只读已装扩展分组、模板名/字节数、问题footer，下拉刷新；重复隔离扩展仍可显示；**无安装/删除/编辑/发布按钮** | 新建页过滤问题扩展，目录页保留诊断，两者不可混为一谈 | TemplateCatalog read-only | 损坏扩展目录可见问题但新建不可选 |

## 3. 会话右上三点菜单与聊天交互

| 原页面/入口 | 原文件与关键行 | 真实底层操作/持久数据 | iOS16或bootstrap限制 | 建议Minis接点 | 验收用例 |
|---|---|---|---|---|---|
| C01 …→Rename…（聊天） | `UI/Chats/ChatController.swift:100–119`；`ChatActions.swift:79–101`；`ChatSummary.swift:54–64` | 改chat title，isNamedByReader=true，之后AI标题不覆盖；空白不改 | 不重命名project/session目录 | ChatRename | 手工改名后AI title事件仍保持人工名 |
| C02 …→Compact Context… | `UI/Chats/ChatActions.swift:103–160`；`ChatRuntime.swift:510–548` | canCompact动态灰度；确认→可取消进度→agent compact；只替换模型上下文为摘要，UI历史仍在；compacted/tooShort/failed/cancelled分流 | 运行/审批等非可压缩状态不能开始 | Native conversationCompact + event result | 取消不假成功；短上下文提示Nothing；历史不丢 |
| C03 …→Open in iGhostVT | `UI/Projects/ProjectActions.swift:75–98,132–169` | 项目使用canonical项目目录，General用安全创建的Temporary/chatUUID；`ighostvt://new?directory=…`，**不附带命令** | 外部App未安装/不能open则提示安装更新，不自动下载安装 | Native external-open | 空格/中文路径编码；项目消失报错；General路径不指到其他chat |
| C04 …→Open in Fila | 同上`:75–98,132–169` | `fila://open?path=…&tab=new`；原生有Fila，**没有Filza入口** | 若Minis另支持Filza应单列新增能力和scheme检测 | FileManager integration | Fila新tab打开正确目录；缺App显示失败；不以网页假目录代替 |
| C05 …→Project→Rename… | `UI/Projects/ProjectActions.swift:29–36,100–130` | 与C01同时存在但语义不同：本项改project displayName；聊天title不变 | 目录身份稳定 | ProjectRename | 两个Rename不会调用同一个后端动作 |
| C06 …→Custom Instructions… | `UI/Chats/ChatActions.swift:30–62`；`UI/Settings/Instructions/ConversationInstructionsController.swift:40–84,96–239` | General显示All Chats；项目显示All Chats/This Project/Project Folder；AGENTS.md或CLAUDE.md只读查看，前两项可编辑/清空 | 项目指令先于全局，两者先于项目文件；不改审批规则；下次消息生效 | Instructions screen | General不出现伪项目指令；外部变更并发保护 |
| C07 …→Export…（项目） | `UI/Projects/ProjectActions.swift:37–48`；`UI/Transfer/TransferExporter.swift:10–167` | transferExport(.project)→任务→分享原生归档；不是导出聊天txt；General无项目导出 | 确认隐私/包含内容；分享结束清理临时文件 | Native Transfer | 取消/失败不发成功toast；导出的项目可导回 |
| C08 …→Distribute… | `UI/Chats/ChatActions.swift:42–62`；`UI/Projects/ProjectActions.swift:49–73`；`UI/Projects/ProjectBuildMethod.swift:8–56` | 每次读manifest决定动态禁用原因；声明式build或合法external script才可分发；General不显示 | 无build描述/无脚本不能凭空构建 | Distribution page | 无构建工作区菜单有禁用说明；加脚本后重开变可用 |
| C09 …→Delete Conversation… | `UI/Chats/ChatActions.swift:65–77`；`ChatDeletion.swift:5–43`；`UI/Root/SidebarController.swift:387–439` | 菜单始终确认；工作中先Stop再close/delete历史；侧栏闲置chat滑删可免二次确认，工作中必须确认 | 不等同删项目 | SharedDelete flow with origin | 工作中显示Stop and Delete；删除失败保留行 |
| C10 侧栏长按/滑动 | `UI/Root/SidebarController.swift:604–707`；`UI/Root/ChatRowAction.swift` | Pin/Unpin、工作中Stop、Delete；置顶独立区，其他按用户lastInteraction分日；搜索标题忽略大小写/变音符 | Pin/改名/输出/审批不刷新最近交互时间 | Sidebar actions | 输出流不会跳到顶部；工作中不允许全滑直接误删 |
| C11 输入栏/模型与运行参数 | `UI/Chats/ChatController.swift:661–741,789–815`；`Composer/Sections/ComposerModelBar.swift:56–130`；`ComposerModelSelection.swift:1–129` | 只列已启用模型；原生支持的reasoning effort和service tier动态显示；per-chat/per-model选择保存；Send/Stop/取消输出走runtime | 无模型先配置；不能给任意模型硬塞全部思考档/加速档 | Native account models + composer selection | 换模型仅显示其支持档；重开chat恢复选择 |
| C12 Camera/Photo/File/Web/粘贴拖入 | `UI/Chats/Composer/Sections/ComposerControlPanel.swift:9–52`；`ComposerAttachmentImport.swift:26–257` | 拍照、多图、系统文件、拖拽、粘贴图/长文本为附件；Web为抓取网页内容再附加；有预览/删除 | 摄像头/照片/文件权限和大小校验原生返回 | Attachment importer/preview | 拒权/坏URL/读失败不产生假附件；发送/重启草稿不丢 |
| C13 运行中队列/草稿/失败恢复 | `UI/Chats/ChatRuntime.swift:66–131,243–354`；`ChatStore.swift:118–241`；`DroppedMessages.swift` | history/draft/live session不依赖选中页；运行中send可队列，Stop后未消费消息回composer；重启reconcile真实session、重放事件防重复 | 不在切项目时取消后台工作；落盘失败需告知而非静默丢失 | Native runtime event reducer | 切项目任务继续；停止后未发送内容恢复；重连不重复消息 |
| C14 审批/思考轨迹/详情 | `UI/Chats/Composer/Sections/ComposerApprovalSection.swift:5–170`；`ChatController.swift:514–547`；`Messages/TraceStepController.swift:4–85` | 需要审批时输入区替换Approve/Deny；root动作先设备主人验证；轨迹可进入思考全文/工具参数结果/审批详情，可选中文本 | 敏感动作不能因Full模式去掉强制确认；截图始终会话确认 | Approval cards + Trace viewer | root拒绝身份验证不执行；审批与精确动作绑定；流式详情可更新 |

## 4. Settings：全部分组和子页

设置根4组、13行：Agent（Model Providers、Permission Mode、Device Passcode、Custom Instructions、Memories、Skills）；Environment（Toolchains、SDKs、Templates）；Git（Git）；About（Version、Open Source Licenses、Logs）。Permission显示当前模式、Memories显示记录总数；其余不是项目计数。根页面右上…还有Open Onboarding、Report a Problem。

| 原页面/入口 | 原文件与关键行 | 真实底层操作/持久数据 | iOS16或bootstrap限制 | 建议Minis接点 | 验收用例 |
|---|---|---|---|---|---|
| S01 根设置/更多 | `UI/Settings/SettingsViewController.swift:9–29,71–114,119–208,222–231` | 固定4组；记忆计数每次显示刷新；Open Onboarding关闭设置重开引导；Report外开GitHub新issue | 无主题/语言/代理网络/环境变量等原设置行，不能冒称原生有 | Settings root + native route | 13行均能进入，Version只读不可点击，更多两项可用 |
| S02 Model Providers列表 | `UI/Settings/Accounts/ModelProvidersController.swift:114–167,209–278,298–333` | agentAccountList；搜索、已登录/账号/密钥分组；未登录进入登录，已登录…含Edit/Models/Sign Out；退出同步清EnabledModels | 账号列表来自原生，不把实际账号/provider写入调研文档 | Provider adapter | 查询无结果/后端失败有状态；退出不残留启用模型 |
| S03 登录/编辑账号配置 | `UI/Settings/Accounts/ProviderLoginController.swift:239–366,373–480,552–669`；`ProviderKeyFormController.swift:38–184` | device-code/browser/API字段多种动态流程；可换方法、粘贴回调；agentSignIn/respond/cancel与事件；secure字段用安全输入；baseURL等非秘密可回显，defaultModel由模型页管理 | 不臆造每provider都支持全部方式；凭据仅原生keychain | Native sign-in task | 取消终止对应登录task；浏览器回来正确续接；密钥不写日志/项目/Defaults |
| S04 Models启用与自定义 | `UI/Settings/Accounts/ModelActivationController.swift:22–76,112–137,185–306`；`EnabledModels.swift:10–44` | 多选/搜索；API账户可添加<=256无空白模型ID、滑删隐藏、Fetch；Save验证每选中模型，可Save Without Verification；保存enabled/custom/hidden ID而非密钥 | 其他账号按其返回模型，不开放无效自定义选项 | ModelActivation | 验证失败不保存本次选择；取消不覆盖；删除可重新添加 |
| S05 Token Limits | `UI/Settings/Accounts/ModelLimitsController.swift:45–75,128–222`；`P/AgentModelLimits.swift` | API模型Context Window/Maximum Output；空=automatic，数字规范化/范围和output<window校验、逐警告确认；ModelLimitsStore本机持久 | 不能超服务器能力；自动输出受上下文四分之一限制；改限额不改变服务端能力 | ModelLimits editor | 非法数拒绝；清空恢复自动；取消警告不写入 |
| S06 Permission Mode | `UI/Settings/PermissionModeController.swift:31–45,95–137`；`AgentPermissions.swift:6–28` | Strict(confirm)/Relaxed/Full，升权确认；Ask Before Using the Screen独立开关；UserDefaults agent.permissionMode/agent.asksBeforeScreen；下一消息生效 | 截图始终确认；Full不豁免强推/重置等精确批准 | Permission preference + native gate | 切Full取消不变；屏幕开关不被Full覆盖 |
| S07 Device Passcode | `UI/Settings/DevicePasscodeController.swift:134–207,209–315`；`P/DevicePasscode.swift` | 状态checking/testing/saved/notSaved/notNeeded/unavailable；Secure输入，Test and Save须确认真实锁屏解锁；成功才keychain保存；Remove只删保存值 | icli>=0.11；有失败尝试记录拒测；测试可能计一次失败；不能用普通网页密码存储替代 | Native devicePasscode state/save/remove | 无密码不显示输入；失败不保存；不输出密码；回前台重查状态 |
| S08 Custom Instructions | `UI/Settings/Instructions/InstructionsEditorController.swift:57–108,151–217`；`Core/CustomInstructions.swift:60–64,129–177,230–239` | Settings编辑allChats；会话入口可按projectID编辑；2000字符/小于16KiB、保存/清空确认，replacing前值做并发保护；存Instructions目录 | 原生优先级和审批边界不变；项目不存在不造scope | Instructions store | 2001字符拒绝；外部同时修改提示冲突；清空后不注入 |
| S09 Memories列表/新增/编辑/删除 | `UI/Settings/Memory/MemoriesController.swift:52–113,117–203`；`MemoryEditorController.swift:124–177`；`Core/MemoryStore.swift:39–41,49–101,139–169` | 全局/项目分组；+新增、title/body编辑、Save、删除；新增为全局，已有项目记忆保持scope；memories.json+revision锁；最多64条/总内容32768字节 | 不能把当前Minis的记忆开关状态当原功能开关；原UI没有记忆总启停 | MemoryStore adapter | stale revision不覆盖；项目重命名更新组名；超限清晰报错 |
| S10 Skills列表/详情/移除 | `UI/Settings/Skills/SkillsController.swift:54–89,101–239`；`SkillTextController.swift:34–67` | Built-in/Your Skills/Problems分组、下拉刷新、点开SKILL.md只读；用户skill/有location问题可确认移除；内建不可移除 | **无逐技能启停toggle，也无内建技能编辑器** | Native skills + read-only preview | 内建无滑删；损坏用户目录可清除；纯只读展示不执行文本 |
| S11 Skills→From Files… | `UI/Settings/Skills/SkillsController.swift:249–312`；`Core/SkillFolder.swift` | 系统文档选择，目录或SKILL.md导入；同名Replace确认；frontmatter、大小、命名等原生校验 | 不任意执行导入脚本；不能覆盖内建保留名 | Skill import | 坏frontmatter/超大文件失败；取消替换保留旧skill |
| S12 Skills→From GitHub… | `UI/Settings/Skills/GitHub/GitHubSkillsController.swift:94–205,259–338,362–592`；`GitHubSkillScanner.swift:84–146,259–344` | repo/tree/blob/raw链接→Find→按commit扫描候选→预览SKILL.md、多选/Select All、不能导入原因、替换确认、下载校验及进度 | 公开内容读取有API限速；符号链接/submodule不跟随；不把此页称插件商店 | GitHub skills importer | 同仓多skill可选；父子冲突正确处理；源commit变化拒绝；限速可重试 |
| S13 About→Version/Licenses | `UI/Settings/SettingsViewController.swift:166–185`；`LicensesViewController.swift:1–120` | bundle版本/构建号只读；开源许可证可查看 | Version非“检查更新”按钮；无原生自动升级开关 | About/licence viewer | 版本显示真实构建，许可文本非空 |
| S14 Logs列表/详情/更多 | `UI/Settings/Logs/LogsController.swift:54–183`；`LogViewerController+Menu.swift:14–175` | 本次启动/会话/早先启动，各保留最近100；非本次可删除；详情搜索、级别/类别筛选、Errors Only、Share .log、行Copy/Copy Message | 本次Clear仅隐藏当前前缀并影响分享，不抹磁盘文件；日志按不可信数据展示 | Journal browser | 清屏不删磁盘；旧log删除含轮换文件；筛选不误显示为删除 |

## 5. Environment：真实目录下载、灰度与限制

| 原页面/入口 | 原文件与关键行 | 真实底层操作/持久数据 | iOS16或bootstrap限制 | 建议Minis接点 | 验收用例 |
|---|---|---|---|---|---|
| E01 Toolchains已装列表/+ | `UI/Settings/Environment/ToolchainController.swift:65–150,200–258` | toolchainStatus返回多个并存安装/default/activeTasks；+含From Apple…和From File…（.apetc）；已运行task可重开 | 后台服务不可用显示真实错误，无虚假“本地已装”列表 | Environment native adapter | 重启后仍列任务/已装记录；pull-to-refresh更新 |
| E02 Apple工具链目录 | `UI/Settings/Environment/ToolchainCatalogController.swift:25–36,90–136,192–239,248–299`；`E/Toolchain/ToolchainService.swift:53–84` | toolchainCatalog；版本/Swift/最高SDK/下载大小、安装勾；未reviewed产品过滤；unsupportedReason行灰色删除线但可点看原因；缓存仅加速 | 不能按“iOS16就全部禁用/全部可用”；禁用理由由签名/产品/compatibility/CPU返回 | Pass-through catalog + reason | 断网保留缓存但setup仍服务端重验；已安装点击不重复装 |
| E03 下载与Swift组件决策 | 同目录`:257–299`；`E/Toolchain/ToolchainService.swift:100–159,184–250`；`ToolchainService+SelfTestSDK.swift:10–82` | 确认大小/Swift/Clang modules能力；supportsSwift=true请求[c,swift]，否则[c]；兼容SDK必要时从enabled source自动下载；任务下载/适配/安装/自测落注册数据 | 缺SDK且无可用源拒绝；Swift不是用户硬开关；工具链package descriptor setup分支本身尚不支持，文件迁移走transferImport | Original setup request and task follower | 请求不得私加Swift；下载完成≠自测通过；失败显示阶段和原因 |
| E04 工具链详情/自测 | `UI/Settings/Environment/ToolchainDetailController.swift:12–75,154–195,237–339,405–452` | 版本/default/Swift最低iOS、自测/语言/架构/文件数/Apple product；…Set as Default/Show in Fila/Export/Remove；自测详情Run Again，值长按Copy | SetDefault只改注册默认，不替换现有项目绑定；被项目引用不能移除 | Toolchain registry / self-test task | 改默认后旧project仍原ID+digest；引用中删除失败 |
| E05 SDK列表/目录 | `UI/Settings/Environment/SDKListController.swift:45–133,164–186`；`SDKCatalogController.swift:102–156,172–207` | sdkList，已装/active import；+读取enabled sources分支数值排序；已装勾选不可再点；**没有按宿主OS/当前编译器灰掉SDK版本** | SDK可导入≠当前工具链可读取；兼容性在setup/projectCheck/build校验 | SDK catalog (do not fabricate disable) | 宿主iOS16仍可列更高SDK；已装不重复导入 |
| E06 SDK其他导入/详情 | `UI/Settings/Environment/SDKCatalogController.swift:211–327`；`SDKDetailController.swift:27–45,85–184` | inbox、HTTPS zip/tar.xz/tar.zst、Files；原生任务；详情版本/Swift interfaces/架构/canonicalName；…Show in Fila/Export .apesdk/Remove，长按Copy | 文件用descriptor；被项目引用不可移除；**无SDK Set as Default UI** | Native SDK import + input FD + transfer | 链接安全和格式原生验；取消/坏SDK不注册；归档可迁移 |
| E07 SDK源配置边界 | `E/SDK/SDKSources.swift:6–17,47–91`；`P/SDK.swift:84–155` | `Environment/sdk-sources.json`决定源/enable/branchPrefix，缺失用默认；sdkList可读状态/branches/problem；**无修改源wire operation，无独立源增删设置页** | 不能伪造“软件源管理API”；APT分发源不是SDK源 | 目录只读；如需编辑须另立新增安全能力 | 源关闭不列其版本；源故障footer显示问题而非空成功 |
| E08 环境任务详情 | `UI/Settings/Environment/EnvironmentTaskController.swift:110–259,335–433`；`P/Environment.swift:5–33` | environmentAttach(taskID,afterSeq,waitMilliseconds)循环；下载量/速度/阶段/warnings/outcome；后台观察/Done/Full Log/确认Stop→environmentCancel；非通用Retry页 | 退出页面不等于取消原任务；终态成功才完成；afterSeq不重复事件 | Shared native task observer | 断线重attach；Stop失败恢复可操作；no event不假成功 |
| E09 iOS/CPU/签名最终门槛 | `Core/HostSigning.swift:3–53`；`Core/HostCPU.swift:46–61`；`P/ToolchainCompatibility.swift:64–96`；`Packages/ApelinToolchain/Sources/ApelinToolchain/Support.swift:218–419` | 最低host、FEAT_LRCPC等CPU能力、libc++符号逐项校验；Swift还有单独最低host和CPU；各release审阅/退役表由原生维护 | **roothide Bootstrap（TrollStore Bootstrap）不支持Apelin工具链/构建**；不能与可用的Dopamine-roothide混同。Bootstrap标记检测返回同一拒绝理由；A12以前缺LRCPC拒绝；不能绕签名限制 | Native refusal verbatim, no fallback | iOS16+A12与A11应不同；Bootstrap目录全工具链附拒绝；SDK目录不随之乱灰 |

## 6. Git：23个原操作（多数为工具/协议，不是原GUI提交面板）

共23项见`Packages/ApelinKit/Sources/ApelinProtocol/AppOperation.swift:92–114`。原UI有Settings→Git与仓库导入流程；status/diff/stage/commit/pull/push等原本主要通过智能体工具。以下均经`E/EnvironmentWorker.swift:154–170,228–282`分派至`E/Git/GitService*.swift`，底层为libgit2，非伪造shell输出。表内“G协议”指`P/Git.swift`。

| 原页面/入口 | 原文件与关键行 | 真实底层操作/持久数据 | iOS16或bootstrap限制 | 建议Minis接点 | 验收用例 |
|---|---|---|---|---|---|
| G01 gitStatus | `G协议:22–54`；`E/Git/GitService.swift:25–34` | branch/head/porcelain index+worktree列表 | 仅当前安全项目目录；非repo返回notARepository | Git status UI | 新增/修改/删除/暂存状态正确 |
| G02 gitDiff | `G协议:56–85` | path可选，staged=false工作树对index，true为index对HEAD，unified diff | 不把diff当补丁执行 | Diff viewer | staged切换反映真实内容 |
| G03 gitStage | `G协议:88–98` | paths数组更新index | 路径限制；无任意host路径 | File selection→stage | 逐文件暂存后刷新 |
| G04 gitUnstage | `G协议:100–110` | paths数组撤暂存不删worktree | 同上 | Unstage | 文件内容保留 |
| G05 gitCommit | `G协议:112–144`；`E/Git/GitService.swift:56–67,705–716` | message；可all=true含新增/修改/删除（忽略文件除外）；author优先请求→Settings/git.json→repo config，返回commitID | 缺author原生拒绝，不写虚构作者 | Commit form + runtime confirmation | 空提交/无作者有原生错误；commit后显示真实ID |
| G06 gitInit | `G协议:146–164` | main无提交，`.git/info/exclude`排除Apelin附件/临时数据 | 已有.git冲突，不覆盖 | Init explicit action | 再点冲突，不丢旧repo |
| G07 gitClone | `G协议:166–182` | HTTPS单分支depth1/no tags到新Projects/projectName；environment任务 | 目标不存在；无SSH；URL不可夹凭据 | Clone-new form | 克隆失败无伪项目成功；不覆盖已有 |
| G08 gitCloneInto | `G协议:184–213` | 导入未触碰Empty workspace，完整fetch，branch空取远端默认；manifest身份保留/冲突裁决 | 不覆盖同名本地文件；仅空workspace | Import into workspace | 同名文件冲突后旧内容完整 |
| G09 gitFetch | `G协议:215–236`；`P/GitHistory.swift:57–99` | 只更新remote refs；可branch比较本地/远端/remoteOnly commits | 工作树不变 | Fetch + comparison preview | 前后文件相同，远端比较更新 |
| G10 gitPull | `G协议:238–252` | fetch后仅fast-forward/upstream | **无自动merge/rebase**；分叉或覆盖工作树冲突不变 | Pull | 分叉报conflict，不替用户选本地/远端 |
| G11 gitPush | `G协议:254–293`；`P/GitHistory.swift:10–42` | 默认普通push；可url增remote但已有URL必须一致；forceWithLease绑定expectedCommit/localCommit | 强推原agent每模式都须精确批准；lease变更零push；不是裸force | Push + fresh fetch preview and runtime gate | 远端在批准后变更拒绝，不能自动重试强推 |
| G12 gitSettings | `G协议:311–342`；`UI/Settings/Git/GitSettingsController.swift:137–196` | 作者+每host用户名摘要；不返回token | 不输出真实账号到日志/报告 | Git settings | 能刷新，无密钥回显 |
| G13 gitAuthorSet | `G协议:344–356`；`UI/Settings/Git/GitSettingsController.swift:203–242` | Name/Email trim，空为nil，Save写Settings/git.json | 不是系统全局git config编辑 | Author form | 未修改Save禁用；保存失败不假落盘 |
| G14 gitCredentialSet | `G协议:358–374`；`E/Git/GitCredentialStore.swift` | 每HTTPS host一条username/token，原生keychain | SecureField；不放项目/UserDefaults/日志；精确host含端口匹配 | Credential secure form | 写后仅摘要；退出UI清内存输入 |
| G15 gitCredentialRemove | `G协议:377–385`；`UI/Settings/Git/GitSettingsController.swift:250–286,463–500` | 确认后删keychain；GitHub Sign Out保留distribution link；其他host滑删 | 不等同删repo | Credential removal | 取消不删；删除后认证操作真实失败 |
| G16 gitRepositoryCreate | `G协议:389–452` | GitHub空仓库，name/visibility(public或private)/owner/description；返回fullName/cloneURL/url，不自动填本地remote | 需GitHub凭据、账号/组织权限；无本地首提交 | Create repository form | 创建后可用真实cloneURL推送；不冒称已推 |
| G17 gitIssueCreate | `G协议:455–505` | 用户指定owner/name、title、body创建issue并返回number/url | 外发内容须确认，不自动附敏感数据 | Issue form | 取消无网络写入；失败显示原生错误 |
| G18 gitSquash | `P/GitHistory.swift:101–171`；`E/Git/GitService+History.swift:11–50` | 先preview(base或count)，执行绑定base/expectedHead/message；保HEAD tree、index、worktree、remote，reflog记旧头 | 至少2 commits；tracked dirty拒绝；不会自动force push | Squash preview+approve | preview不写；头变拒绝；执行后remote未改 |
| G19 gitRemoteList | `P/GitRemotes.swift:10–52,160–171` | remote fetch/push URL，夹敏感信息会隐藏 | 不把URL内凭据显示出去 | Remote list | 恶意URL返回hidden，不泄密 |
| G20 gitRemoteSet | `P/GitRemotes.swift:56–80,100–157` | 合法name/HTTPS无凭据URL；增/改remote | 非HTTPS/非法名拒绝，不默认为add成功 | Remote editor | 改既有远端先确认，结果刷新 |
| G21 gitRemoteRemove | `P/GitRemotes.swift:85–98` | 只删remote配置/refs语义由libgit2，不删远程仓库 | 精确确认remote | Remove remote | 误输入URL作name被拒绝 |
| G22 gitResetPreview | `P/GitReset.swift:22–109` | fetch后列丢失commits、tracked改动、被覆盖untracked/ignored、manifest策略；计数全量/列表最多50 | 不移动本地工作树 | Reset read-only preview | 对照真实丢失内容，preview后文件未动 |
| G23 gitResetToRemote | `P/GitReset.swift:111–153`；`E/Git/GitService+Reset.swift:26–120` | expectedRemoteCommit/expectedHead/expectedURL重验；先建apelin-backup/时间分支保存丢失内容，再重置；保projectID | 每模式精确批准；远端/本地变化拒绝，不能自动刷新后无确认重试 | Preview-bound destructive action | 有备份branch；批准后任一状态变更零重置 |

## 7. GitHub登录、构建分发、软件源发布的真实范围

| 原页面/入口 | 原文件与关键行 | 真实底层操作/持久数据 | iOS16或bootstrap限制 | 建议Minis接点 | 验收用例 |
|---|---|---|---|---|---|
| D01 Settings→Git→GitHub登录 | `UI/Settings/Git/GitHubDeviceFlow.swift:3–29,67–161`；`GitHubLoginController.swift` | 原UI支持设备码→浏览器授权→有节流轮询→读登录名→gitCredentialSet写原生keychain；repo/workflow scope用于代码及workflow发布 | 拒绝/过期/slow_down/取消都要处理；token不回流项目；也有协议级手工host凭据配置但原Git设置没有普通token编辑行 | Secure PAT form或移植原设备码流程（明确不同登录方法） | 设备码到期可重来；退出GitHub link仍在；不存token到Defaults |
| D02 distributionRepositoryList | `P/Distribution.swift:58–104`；`E/Distribution/DistributionService.swift:39–91` | repositories=false仅本地linked；true向GitHub列自己/组织可push repo及组织；`Settings/distribution.json`存repo与clone项目关联 | 需真实网络/权限；不是APT源搜索接口 | Repository settings | 无账户返回无account/空repo；本地link读取不需联网 |
| D03 distributionRepositoryCreate | `P/Distribution.swift:106–124`；`UI/Settings/Git/DistributionRepositoryFlow.swift:24–99`；`E/Distribution/DistributionService.swift:94–164` | 选账号/组织、名字默认packages；创建public repo→模板workspace→commit/push→开Pages(workflow)→链接；environment task | 创建可部分完成，warnings要显示，不能一律失败后自动再建 | Create source flow | 返回sourceURL可复制；真实workspace出现在Projects；中断后不假完成 |
| D04 distributionRepositoryLink | `P/Distribution.swift:126–148`；`UI/Settings/Git/DistributionRepositoryFlow.swift:101–139` | 选择可push repo，确认；clone或复用项目；仅补缺模板、commit/push、开Pages；overwrite=true更新首页/README/icon/workflow/index，保debs/depictions/banners | 更新覆盖用户改过的维护文件须破坏性确认 | Link/update source | 普通link不覆盖旧文件；Update取消不改远端 |
| D05 distributionRepositoryUnlink | `P/Distribution.swift:150–158`；`UI/Settings/Git/DistributionRepositoryFlow.swift:141–158` | 只删本地link，GitHub repo及项目不删 | 不能把Unlink做删除项目/远端 | Unlink confirm | 解绑后项目/GitHub都仍在 |
| D06 已关联软件源/卡片 | `UI/Settings/Git/GitSettingsController.swift:345–462`；`RepositoryCard/RepositoryCardController.swift:36–63,103–178` | 源地址点复制；长按Copy/Open GitHub/Card/Update/Unlink；卡片QR为Irisin添加源链接，可存Photos/改title/icon/移除icon/本机打开Irisin；样式按repo本机存 | 这不是发布站点远程编辑器；照片addOnly授权 | Source detail/card | 二维码能导入同一sourceURL；改卡片不改远端repo |
| D07 Distribute项目首屏 | `UI/Projects/Distribution/ProjectDistributionController.swift:89–143,273–350,354–542`；`UI/Projects/ProjectBuildMethod.swift:8–56` | 项目信息/已有packages/roothide或rootless单选/Before Distributing检查；只打开或换target不启动构建；warning建议可确认继续；error blocker不可Build；Ask Agent to Prepare发会话请求 | 无build说明或external script禁用；bootstrap目标不等同宿主可运行性 | Native projectCheck(purpose:distribution) | warning与error区别；空workspace不出现虚构可构建target |
| D08 一目标一次Release构建 | `UI/Projects/Distribution/DistributionBuildController.swift:21–168,240–375`；`P/Build.swift:128–172` | BuildStart release+bootstrap；buildAttach流显示Preparing/Compiling/Packaging/Verifying；workspace为Running Build Script；Stop→buildCancel；失败Retry新任务，成功Distribute；…Build Log | 原构建管线再验digest；roothide Bootstrap签名拒绝不可绕；**本页不安装包** | Build task page | 成功必须有artifact；换目标再独立构建；退出观察不自动取消 |
| D09 已构建包/共享 | `UI/Projects/Distribution/DistributionPackages.swift:8–139,161–221` | 直接安全读`Builds/artifacts/*.json`；Release配置本地拼写大写；声明式按当前package版本，workspace按最新release版本；每target最新且digest匹配；Built/Shared/Published；分享原deb并记完成状态 | **无build-artifact-list wire**；共享前canonical路径+hash重验；不能从任意文件选择称“构建产物” | Scoped native artifact reader + share sheet | 篡改deb不列/不分享；用户取消share不记Shared；不重打包 |
| D10 distributionPublish | `P/Distribution.swift:160–200`；`E/Distribution/DistributionService+Publish.swift:22–115,118–193` | 1–16个Builds下deb、逐个digest与文件名先全验；fast-forward源clone→复制debs/包名_版本_架构.deb→一次commit/push；同字节skip，同版本异字节拒绝 | 单文件<=100MB；无linked时原UI打开Git设置后让用户再发布；原agentStrict精确批准且所有模式仅用户要求才可发 | Publish selected artifacts + runtime gate | 一包篡改整批不发；双bootstrap一次commit；重发幂等 |
| D11 distributionRelease | `P/Distribution.swift:202–338`；`E/Distribution/DistributionService+Release.swift:40–144,240–338` | 项目GitHub remote(origin优先)，可输入owner/name；同package同版本；v版本tag绑定已push commit；draft上传原deb+SHA256SUMS再发布stable；已有release补齐同字节跳过，异字节拒绝；Open Release | tag不移动、不强推；切断可重跑填draft；无账号authenticationRequired；不支持任意资产/重建包 | Release preview(tag/commit/files/digests) + runtime | notPushed拒发；tag不同commit拒绝；断线重发不产生不同包 |
| D12 插件/源发布“无”的边界 | `UI/Projects/TemplatesController.swift:42–103`；`P/Distribution.swift:106–338`；四开发扩展manifest | 有开发扩展manifest/模板/工具扩展，有Tweak/Preferences产品打包，有GitHub Pages APT源及Release发布；**无插件市场上传页、无任意APT源增删管理页、无通用pluginPublish API、无一键提交公共共享源目录API** | 给公共源写入仓库清单/PR需正常Git/issue/用户工作流，不可把“发Release”说成公共源已收录 | 分开“开发插件产物”和“Apelin扩展包”；不造原生能力 | UI不出现假成功“已发布所有源”；只对真实返回URL报完成 |

## 8. 其余产品页面/原生工具与总体验收

| 原页面/入口 | 原文件与关键行 | 真实底层操作/持久数据 | iOS16或bootstrap限制 | 建议Minis接点 | 验收用例 |
|---|---|---|---|---|---|
| X01 首次引导/重新打开 | `UI/Onboarding/WelcomeFlow.swift:6–74`；`WelcomeEnvironmentPage.swift:77–116,199–246`；`WelcomeProjectPage.swift`；`WelcomeNotificationsPage.swift:68–139` | Welcome→环境推荐安装/跳过→模型→GitHub/源→新项目→通知→风险提示→finish；welcome seen版本持久；重用真实子流程 | 环境推荐依据catalog/status/sdk sources；拒权可去系统Settings；不推荐不可用工具链 | Onboarding coordinator | 允许跳过；原生拒绝不硬推荐；完成创建选中项目 |
| X02 apelin仓库链接导入 | `UI/Projects/RepositoryImport/RepositoryImportController.swift:101–153,182–285`；`RepositoryImporter.swift:29–130`；`Apelin/Application/ApelinLinkRouter.swift` | URL路由到独立导入页：仓库/branch只读、已导入可打开、设备名称可改；创建workspace后原生cloneInto、失败清理、成功打开项目 | 不同于新建Empty的“首条代理导入请求”；并发导入去重 | Native import-link coordinator | 已导入不重复克隆；取消清理仅新建半项目 |
| X03 项目/工具链/SDK迁移 | `UI/Transfer/TransferOpener.swift`；`TransferImportController.swift`；`P/Transfer.swift` | `.apeproj/.apetc/.apesdk` inspect→显示元数据/兼容理由/目标命名→确认import；export为environment任务 | 文件descriptor和安全归档校验；工具链导入也受签名/host限制，不能改成普通文件复制 | Descriptor-aware Transfer facade | 错后缀/恶意路径拒绝；导入失败不残注册；无可用性伪装 |
| X04 Agent原生工具全集接点 | `P/AgentToolName.swift:12–93`；`Agent/Tools/ToolCatalog.swift` | 文件读写查找展示、shell；SDK framework/header；build/install/remove/list/publish/release；respring/confirmLoaded；logs/crashes/symbolicate；screen capture/tree/interact；memory/skills；notification/web/feedback；project/template/conversation；toolchain/SDK/environment，Git另见23项 | 原工具的权限/路径/审批/descriptor不可因新UI绕过；没有原页面不需伪造一个“软件商店” | Native tool facade + trace/approval cards | 每工具返回原生success/error/task，不用JSON示例冒充执行 |
| X05 活动、通知、深链 | `Apelin/Application/ConversationNotices.swift`；`Apelin/Widgets/ChatWidgetPublisher.swift`；`Widgets/Shared/ApelinLink.swift` | 后台完成/需批准等会话通知，活动/小组件快照与打开对应聊天深链 | Live Activity须按系统可用性与权限；不影响聊天真实状态 | Notifications/widgets optional platform bridge | 点通知打开正确项目chat并清未读；拒通知不丢任务 |

| X06 摘要/附件独立预览页 | `UI/Chats/Messages/ChatCompactionController.swift:4–49`；`UI/Chats/Composer/ComposerAttachmentPreview.swift:8–60` | 压缩留下的Summary及AGENTS文本为只读可选中sheet；附件Quick Look创建临时副本、可切当前附件，退出销毁副本；不编辑源文件 | iOS26边缘效果回退iOS16；预览失败须显示错误 | Summary viewer / QLPreview | 读摘要不改上下文；预览结束清临时副本 |
| X07 输入框编辑菜单/硬键盘 | `UI/Chats/Composer/Input/ComposerInputView+TextView.swift:6–69,96–130`；`UI/Chats/Composer/ComposerBehavior.swift` | Insert New Line、Paste as Attachment（剪贴板有字符串才可用）、More；Return按ComposerBehavior处理，⌘Return发送、⌥Return换行；粘贴图片/长文本可转附件 | 这些行为不是Settings里另有公开开关；原有偏好/常量按实现读，不能虚构设置项 | Composer editor | 键盘发送/换行与UI一致；读取剪贴板仅在用户粘贴动作 |
| X08 消息文本服务菜单 | `UI/Chats/Messages/ChatMarkdownView.swift:170–215`；`UI/Chats/Messages/TraceStepController.swift:74–84` | 保留系统Copy/Select All等可用服务；不足时补Look Up/Share，17.4+才补Translate；轨迹详情复用相同选中文本菜单 | **iOS16不能展示仅17.4可用的原生翻译入口**；不把引用文字当代理命令 | Native selection services | iOS16有词典/分享但无伪翻译；选区分享不泄整条消息 |
| X09 构建后星标提示 | `UI/Feedback/StarPrompt.swift:6–87`；`StarPromptState.swift` | GitHub已登录时累计完成构建，每10次提示，Maybe Later后再10次、最多3次；每日最多查star状态；用户点Star Now才feedbackStar | 非构建成功本身一部分，不得静默星标；Minis移植应明确是否保留原品牌提示 | Optional explicit feedback prompt | 失败构建不计；取消/未登录不发star请求 |

### 集成的硬性验收顺序

1. **数据正确优先**：项目稳定目录/UUID/显示名分离；General Chat隔离；未读计数；创建成功选中；恢复与多chat不串档。
2. **页面完整**：顶部新建菜单、底部项目菜单/All Projects/+、7模板与目录动态项、13设置行全部可进入；项目/聊天两个Rename、Fila/iGhostVT和General差异无遗漏。
3. **真实协议**：23 Git + 6 distribution原操作均能发到运行时；异步任务按handle/afterSeq/终态观察，不把返回handle视成功；停止与取消观察明确区分。
4. **不可自造**：源列表/工具链灰度/Swift/SDK兼容性按原生；SDK源增删、插件市场、Filza、SDK默认按钮、任意merge/rebase/裸force都不得标为“原已有”。
5. **敏感与破坏性**：SecureField、无项目/Defaults/log token；runtime精确确认保留；强推lease、reset预览+备份、squash head绑定、发布包digest和tag/commit都受原生复核。
6. **故障实测待做**：iOS16 A11/A12+、Dopamine-roothide、rootless、roothide Bootstrap各跑；断网/后台/重启/任务超时/文件篡改/并发修改/权限拒绝均测试。源码静态检查不等于Xcode语义编译或真机验收通过。

### 后续授权变更（与最初只研究要求分开）

父任务随后授权新增可操作Git/构建分发UI，限定`DevelopmentGit*.swift`、`DevelopmentDistribution*.swift`新文件，并提供`DevelopmentAPI.send/sendRaw`；不改原协议或主线程文件。新增GUI会把原来主要为代理工具的操作显式呈现，应标为“Minis提供入口，复用Apelin原操作”，不得伪称这些面板原已存在。工程测试及文件接口另随交付说明列出；本报告的原功能事实不因此改变。
