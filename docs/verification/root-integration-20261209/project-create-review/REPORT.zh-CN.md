独立审查结论：现有截图只能证明空工作区的 projectCreate、列表刷新及进入会话路径曾成功，不能证明其余模板遇到共同导航故障，也不能证明设备没有 SDK。未取得失败 envelope 前，不应绕过工具链/SDK 校验。

审查根：/var/minis/workspace/mdv（无 .git，不能提供 Git commit）。20 文件快照清单 review-hashes.json 的 SHA256 为 9b9d82f443e6c8134c364a1ce8a40038d71301339f9a4cfd4b2a42455d97672f。以下行号均为 baseline 快照。所有写入位于 /var/minis/workspace/project-create-review；未修改 mdv。

1. 创建分界已确认。DevKit/Apelin/Packages/ApelinKit/Sources/ApelinBuild/Worker/BuildWorker.swift:198-216 中 empty 直接 createEmpty，其余调用 ProjectStore.create。ApelinProject/Project/ProjectStore.swift:160-190 读取默认工具链、选择其可读的最新注册 SDK，并拒绝缺工具链、无兼容 SDK、ID 无记录或 digest 不存在。空工作区不经过这些检查。SDK/工具链列表为空、默认 ID 失效、记录未完成、注册 JSON 损坏均需根据设备错误排查，不能从截图选定其中一个。

2. 默认参数基本与原生一致。src/ios/DevelopmentKit/DevelopmentNewProjectView.swift:92-100 seed 默认值，:147-151 不发送等于默认值的字段；Apelin/Interface/Projects/NewProjectController.swift:333-337 直接使用默认 values=[:]; ApelinProtocol/Operations/Project.swift:103 默认 [:]。因此未编辑六个内置模板字段时，SwiftUI 与原生的 values 都为空。ProjectStore.swift:192-204 优先将 productName 从项目名生成，随后采用模板默认值；不要把所有显示的默认值强制提交，那会覆盖产品名自动生成规则。

3. 已证实的参数编辑缺口。DevelopmentNewProjectView.swift:73 仅小写 contains("list"/"map")，不提示原生 camelCase 类型；:152-160 switch 未识别 bundleIDList/executableList/architectureMap。没有数组/对象默认值时合法 JSON 被当成字符串；已有默认值时 array/object 兜底掩盖问题。当前内置 tweak targets 为 bundleIDList 且已有数组默认值，所以此缺口不能解释其默认创建失败。原生类型证据：ApelinProject/Extensions/Templates.swift:74,202-241。enum 字段允许值在 ExtensionManifest 中，但 ApelinProtocol/Operations/Project.swift:40-52 没有 values/maxLength/required，BuildWorker.swift:151-158 也没有传输这些元数据；目前 UI 只能文本输入并等引擎校验。六个内置模板没有 enum。建议另行做兼容的 optional allowedValues 元数据与 Picker，而非猜选项或改成 JSON 对象。

4. 名称差异确实存在。ApelinCore/ProjectName.swift:26-53 允许最长 255 UTF-8 字节；模板的 projectName 约束在 Templates.swift:49 为最多 64 字符。65 个 ASCII 字母可过目录名检查但被模板拒绝；空工作区只检查目录名。中文名本身不是不支持：ProjectStore.swift:294-309 的 identifier 无 ASCII 时返回 nil 并采用模板产品名，:313-326 slug 为空时使用 project。默认水果名不触发长度问题。建议展示 ProjectName.reason；对非工作区按模板真实规则提示长度，不改引擎规则。

5. 错误可见性是优先修复项。DevelopmentNewProjectView.swift:78 的错误 Section 位于所有模板后；:168 仅赋 problem，无原生弹窗。原生 NewProjectController.swift:352 用 presentNotice，用户不必滚到底部。DevelopmentAPI.swift:52-55 保留 message/code，但 UI 不展示 details，请求 ID 也未加入抛出错误。DevelopmentCenterView.swift:24-35 仅记操作和 code，手动 console 才保存完整 result（:38-59）；它不是创建表单的完整错误日志。

6. 未发现主 actor 同步等待死锁证据。DevelopmentAPI.swift:44-50 使用 continuation await，DevelopmentRuntime 是 actor，Upstream/DaemonClient.swift:52-83 在独立 XPC queue 回调，非 semaphore/dispatch_sync。常规调用边界约 30 秒（DaemonClient.swift:37,57）；请求总边界 110 秒。DevelopmentNewProjectView.swift:162 的 workspace.reload 在创建成功之后，随后才 dismiss/onCreated。DevelopmentWorkspaceStore.swift:85-108 会等已有 reload，也会吞掉刷新错误并存入 error；DevelopmentProjectCatalog.swift:20-50 每个项目额外读取 manifest/icon。大量项目或服务问题会表现为创建后的等待，但无法单凭截图判为卡死。应区分“正在创建”和“项目已创建，正在刷新列表”。

7. 导航为成功后公共代码。DevelopmentNewProjectView.swift:161-167 在收到成功之后 reload、选项目、dismiss、下一主队列回调；DevelopmentNavigation.swift:35-38 的回调排入提示并发 newChatRequested。这里没有按 app/tweak/CLI 分支。原生 NewProjectController.swift:347 在 dismiss completion 中回调，SwiftUI 单次 main.async 并不等同动画完成，存在应单独测试的时序风险。若 projectCreate 明确报错，先修其错误；若 projectCreate 成功且 projectList 可见但不跳转，再查 sheet onDismiss/回调生命周期。刷新失败时 fallback project 没被插入 workspace.projects，回调虽收到 project，后续上下文仍可能暂时找不到；这是已创建后的另一问题，不应重试创建。

8. 环境流程必须与原生保持一致。EnvironmentStores（ApelinProject/Environment/EnvironmentRegistry.swift:119-206）读取 DataFolder 的 Environment/Toolchains/registry.json 与 SDKs/.registry；:157-166 仅将 selfCheckPassed 的组件列为 c-family/swift，但 defaultToolchainID :197 仍取 defaultID 或第一个记录，不自动修复失效 defaultID。工具链安装在 ApelinEnvironment/Toolchain/ToolchainService.swift:496 要求 C 自检通过才最终注册；Swift 能力、CPU、编译器可运行性、SDK 实际路径和版本等进一步检查在 ApelinProject/Project/ProjectCheck.swift:240-375，并非全部发生于 create。原生向导 WelcomeEnvironmentRecommendation.swift:44-70 按设备支持、C/Swift 自检与兼容 SDK 配对。src/ios/DevelopmentKit/DevelopmentEnvironmentDetails.swift:62,78-80 已支持设置新项目默认工具链。DataFolder.swift:12,16-19 的实际隔离根为 mobile home/Documents/com.zengniu.minis.devkit，独立 Apelin 应用有环境不代表 Minis 隔离环境也有注册记录。不得指向另一个应用的数据目录或伪造 digest。

可合入候选补丁 candidate.patch 只改 DevelopmentNewProjectView.swift 与 DevelopmentAPI.swift：创建失败弹窗、顶部阶段指示、原生结构参数 JSON 解析及字段名错误提示、请求 ID 保留、空白名称自动命名标志一致。不改变项目创建门禁、values 默认省略规则、环境选择及成功导航。它改善可诊断性和已证实的编辑错误，不宣称已修复截图所示全部失败。
补丁 SHA256：eb2df1f8f4baa06eb9602bf94f64ce90897fc64c6ebde7968437bb09291f4135。
NewProjectView 基线：da3710c6f7ad80de6b704557a9b3acb0ec198878bd99da7f69513d379f330fad。
API 基线：5f09725616ed616b17d06ce5fd7c4cdbdc734677e25a4db16072980212ebf72f。

已跑验证：
- 上游 Python schema 的 manifest 校验、check_template（含摘要/占位符/default）、instantiate、validate_project 与 project_digests：UIKit ObjC/Swift、CLI C/ObjC、preferences、tweak 共 6/6 通过。使用样例注册 ID/digest；未执行完整 check-templates.py 的站点图标检查及构建部分。
- 两个候选 Swift 文件 tree-sitter 无语法错误；不是 Swift typecheck。
- Python 复刻 UI 默认省略规则得到 6 个 values={}；原生参考 validator 对无默认值的三种结构参数验证原字符串拒绝、JSON 数组/对象接受；非法 enum 和 65 ASCII 字符模板名均拒绝。
- git apply --check 在独立 baseline 与当前 mdv 上均通过；最后复核 20 个被快照文件与主目录 hash 全部一致。没有 Swift 编译器、Xcode、Apple SDK 或设备执行。

合入建议：主代理在其统一变更中先执行 git apply --check /var/minis/workspace/project-create-review/candidate.patch，再按实际改动合并；遇到上下文变化参照快照重做，不覆盖 root/Irisin+round3 修改。

下一轮设备取证与测试：
1) 在同一个 Minis 原生环境读取 hello、extensionList、toolchainStatus、sdkList（readSources=false），保留完整 ok/error/message/reason/request_id、defaultID、component selfCheckPassed、path/contentDigest、newestSDK 和 SDK version/digest；不拿 Alpine clang 或独立 Apelin 状态代替。UI 手动 console 可执行，无需放宽代理开关。
2) 使用短 ASCII 唯一项目名且不编辑模板参数，记录一次 projectCreate 完整结果。只有确认前次失败且未创建才另试；出现 outcome_unknown 先 projectList/manifest 对账，禁止自动重放 mutation。
3) 成功响应按 projectID 查 projectList：存在但未导航→查 sheet 生命周期；不存在且 skipped>0→查 catalog/scoped manifest 解析；刷新报错→保留成功结果，恢复列表，不重新创建。
4) 必测无工具链、有工具链无 SDK、仅过新 SDK、失效 defaultID/缺 digest、C-only 工具链创建 Swift 后 projectCheck 拒绝、正常兼容环境六模板、修改 tweak targets 数组、无默认结构字段、非法 JSON/enum、65 字符名称、重复名称；确认拒绝均可见且不留 staging。
5) 在 Xcode 中 typecheck/build 本补丁，在实际 rootless/roothide 环境分别验证。导航成功、创建成功、projectCheck 成功、build/install 成功分别记证据；本轮没有这些成功结论。
