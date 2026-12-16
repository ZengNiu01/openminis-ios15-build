# iOS 导航只读审查 A

主工程 `/var/minis/workspace/mdv` 未被本审查修改。两份建议补丁只生成在本目录，交由 E5E4C8E3 统一合入。审查基线时间为 2026-12-08T17:05:46Z；主工程正在并发修改，以下区分已交付版、首次快照与最后复核版。

## 结论与证据

1. **会话报错能定位到自写 registry 解析失败，不能直接认定 String/AnyHashable 是唯一根因。** 已交付包 `full-source-20261208-phone-confirm/Minis-ZN-Apelin-complete-source-20261208-phone-confirm.zip` 中 `MinisLegacyNavigation.swift:28–30` 的精确兜底文案就是 `Navigation destination unavailable`。出现此文案说明 `destinations.values` 中所有 resolver 均返回 nil（包括表为空）。同文件 64–67 用 `[AnyHashable]` 原生栈 + 仅注册 `AnyHashable.self`；99–111 在 ViewModifier.body 求值时向普通字典写注册，没有发布变更、就绪握手或卸载处理。若解析先于注册，后续字典写入本身不会使已有 fallback 失效，这是可构造的抽象调度风险，尚不是实机执行轨迹。`ContentView+Layout.swift:44–46` 的 String builder 位于 stack 内容内部，按源码的祖先环境关系应能接收 router，因此没有证据把环境未注入断言为既定事实。

2. **最后复核版已把 iOS 16+ 从自写 registry 中移出，方向合理。** `MinisLegacyNavigation.swift:55–63,75–93,141–147` 使用原生 `NavigationPath`、恢复底层 Hashable 类型并原生注册 `String`/`SettingsDestination`；无外部 path 的独立 sheet 重置继承路由环境。首次快照还存在 native setter 只处理 pop、value link 直接走原生 append 的中间状态；最后复核版 168–175 已改为通过 `minisModernPath` 更新外部 path，避免远端会话值链接的 push 被 getter 丢弃。不要再叠加一份旧导航补丁覆盖主代理修订。

3. **新建项目有确定的“读取即锁关闭”路径，建议合入补充补丁。** `DevelopmentProjectsView.swift:37–43` 的 + 打开 sheet；浮动新建入口 `DevelopmentNavigation.swift:35–38`、开发中心 `DevelopmentHomeView.swift:43–46` 均复用 `DevelopmentNewProjectView`。新建页 87、102–103 首次 `.task` 读取模板时设置 `working=true`；80、83、86 同时禁用表单、取消按钮与手势关闭。`DevelopmentAPI.swift:43–49` 以 continuation 等待服务并配置 110 秒超时，模板未返回期间用户确实无法退出；这是界面锁定，不足以证明 MainActor 卡死。Apelin 原生 `NewProjectController.swift:161–180` 的读取不会调用 `setCreating`；只有实际创建时 299–307、329 才锁住关闭。补丁分离 catalogLoading 与创建 working，读取阶段保留取消/下拉关闭，实际创建仍保持原保护。

4. **Git/分发要按入口区分。** 项目详情 `DevelopmentProjectsView.swift:87–92` 全是静态 `NavigationLink(destination:)`，不经过值路由 registry，也没有在目的地再包 stack。`DevelopmentGitView.swift:38–57` 首页只有静态列表，无 `.task`/`.onAppear`/API 调用；因此后台 Git 服务慢响应不能解释“详情点 Git 后整个 UI 冻结”。分发首页 `DevelopmentDistributionView.swift:81` 才启动读取，108–109 的本地 artifact 扫描已放入 `Task.detached`。源码不足以证明这两条静态 push 的具体卡死根因；需要在设备采集挂起线程或 Time Profiler，不能用“改名兜底文案”当作修复证明。

5. **会话菜单另有确定的无反馈等待路径。** `DevelopmentNavigation.swift:78–92` 在 `await workspace.reload()` 后才设置 `showing=true`，Git/分发/文件/终端/项目管理共享该路径。`DevelopmentWorkspaceStore.swift:86–99` 会合并并等待已有 reload；服务慢时页面没有反馈。第二份补丁立即呈现可关闭的加载 sheet，仍等 reload 后再做项目绑定判断，关闭时使 generation 失效，防止完成后重新弹出。Fila 继续沿用原先刷新与打开路径。

6. **不支持把递归 generic 元数据或嵌套 stack 当成已经证实的根因。** 已交付导航文件 90 与最后复核版 128 均已有 `.background(AnyView(MinisNavigationPush(...)))`，泛型递归边界已擦除；它不能证明 SwiftUI 在设备上没有其他递归展开，但本次没有“漏加 AnyView”的证据。新建 sheet 内再有独立 stack 属于不同 presentation，不等同同一 push 层级内嵌套 stack。Apelin `ProjectPickerController.swift:142–151` 选择同一 UINavigationController push 新建页，可作为后续简化设计；仅凭源码不能断言当前双 sheet 导致死锁。

7. **iOS 15 仍保留自写 registry 风险。** 最后版 150–155 仍在 body 内写普通字典，116–132 的隐藏 push 可先解析，且字典无就绪发布、无作用域注销，同类型多注册按最后写入覆盖。优先为应用现有 String/SettingsDestination 使用显式、同步的 typed route resolver，或用独立 UIKit host 管理路径；若继续 registry，需让栈显式拿到确定的注册配置，并定义注册就绪与失效策略。不要仅给字典加 `@Published` 后继续在 body 同步写入，会引入“视图更新期间发布”的新问题。设备诊断应记录 router ObjectIdentifier、Value 类型、注册键、path depth，以及注册/解析时序；避免记录会话内容。

## 其他入口审核范围

- `DevelopmentProjectsView.swift:69–72,87–95`：文件树、配置编辑、自定义指令、Git、分发、终端、SDK、诊断、导入导出、任务历史均使用静态链接，未发现目的地顶层再次包 stack。
- `DevelopmentFileViews.swift:21–24`：目录递归与编辑器静态 push；44、49–55 为异步读取，编辑页 80–86 保留自定义返回，读取不锁关闭。
- `DevelopmentEnvironmentView.swift:23–26,39,53–68`：工具链/SDK详情及目录使用宿主 stack；任务新 sheet 在124–127 建独立 stack。
- `DevelopmentNativeSettingsView.swift:9–11`：密码、权限、自定义指令使用宿主 stack；模板、安装项、软件源、诊断与任务详情的首次读取同样未发现同步 semaphore/main.sync 导航等待。
- `SettingsSheet.swift:395` 的 SettingsDestination 与本地/远端 String 会话共同列入跨入口回归。`DevelopmentAPI` 是 MainActor facade，但 `await DevelopmentRuntime.shared.execute` 跨至 actor（`DevelopmentRuntime.swift:9,44`），continuation 会挂起；“标了 MainActor 所以请求阻塞主线程”不成立。JSON 编解码仍在主 actor，需要实机 profile 才能评估长尾。

## 补丁和验证

- `new-project-read-only-load.patch`：仅修改 `DevelopmentNewProjectView.swift`，分离只读模板加载和真正创建状态。
- `chat-project-loading-feedback.patch`：仅修改 `DevelopmentNavigation.swift`，会话项目菜单先显示可关闭加载反馈。
- 已对当前 mdv 运行两份补丁的联合 `git apply --check`，成功；未执行 apply。
- `verify_navigation.py` 的 11 项源码/抽象状态校验通过；它只说明证据与抽象顺序风险一致，不能证明实际 SwiftUI 调度。
- 两份建议 Swift 文件、已交付导航和最后复核导航的 tree-sitter Swift 解析均零错误；没有 Swift typecheck、Xcode、iOS SDK、模拟器或设备运行，因此不宣称编译通过或故障已消失。
- 必须在 iOS15 与 iOS16+ 分别回归：冷启动打开本地/远端会话、首页+及开发中心新建、所有项目+取消与再打开、Git首页与命令页、分发与仓库设置、文件目录两级及返回、SDK任务页、Settings深链；分别覆盖服务正常/不可达/慢响应，执行取消后确认不会迟到重弹。

## 审核 SHA256

| 文件 | SHA256 |
|---|---|
| 已交付 MinisLegacyNavigation.swift | df52ac3c7ce9d28f5af29133c033c35ca1b1215e1e92161b1cee5db74f0c7337 |
| 首次快照 MinisLegacyNavigation.swift | 84f946dd91017fb5ab2c0155a63f6939ed6ba08e7bff16b0aaa927544aba33af |
| 最后复核 MinisLegacyNavigation.swift | efe4d774cf5a4af0b26e245a76fe7d827fed0656ed6c0bccb8fcdedd4579ad26 |
| DevelopmentNewProjectView.swift | da3710c6f7ad80de6b704557a9b3acb0ec198878bd99da7f69513d379f330fad |
| DevelopmentNavigation.swift | 94cbb20de24d15025a1b6dbdec0e38247bebbfa6baccd22f85815de4aac25629 |
| DevelopmentProjectsView.swift | 8283c8210487539153b33e0fefe7aa550e7203253c861eedf0db5e9a50f92283 |
| DevelopmentGitView.swift | fc0b27cfd8b629b9497e99e91118e440ee7206cb803c03da338595969ba643d2 |
| DevelopmentDistributionView.swift | c91c3e10742f2f14271d9130828a0829ec54a0fcc7938ef1373d7d02763914f7 |
| ContentView+Layout.swift | 495b38984ccbebcad707738840904c19b6495c90129cd8c71ceaccb732ec8422 |

全部86个快照文件哈希在 manifest.json；历史源码成员及出处在 history-manifest.json。最后校验相对初始快照的导航文件与 DevelopmentAgentSessions.swift 发生并发变化，建议补丁的两份输入文件未变。
