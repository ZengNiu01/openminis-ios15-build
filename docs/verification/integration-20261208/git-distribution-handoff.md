# Git / Distribution UI 交接（静态检查，不是 Xcode 编译）

## 文件与入口

新文件全部位于 `src/ios/DevelopmentKit/`，均为允许独占的新文件，未改主线程文件或原协议：

1. `DevelopmentGitView.swift`：`DevelopmentGitView(projectID: String)`；19个项目/仓库操作入口，另4个Git设置操作由设置页提供，共23个原操作；差异/暂存/提交、两种克隆、fetch/pull/push、remote CRUD、仓库/issue创建、squash、reset全部真实请求。
2. `DevelopmentGitSettingsView.swift`：`DevelopmentGitSettingsView()`；作者保存、凭据摘要、SecureField手工host/username/token、移除、GitHub设备码登录入口。
3. `DevelopmentGitHubDeviceFlow.swift`：从Apelin0.4.12原文件改名复用，保留GPL来源；repo/workflow设备码、slow_down及到期逻辑，无第三方秘密配置。
4. `DevelopmentGitHubLoginView.swift`：用户复制设备码/外开GitHub、轮询/取消、安全写入gitCredentialSet；只把token留于当前内存，不显示响应体。
5. `DevelopmentGitTaskView.swift`：environment/build attach跟踪，afterSeq、不把handle当成功，停止/重新连接；退出仅停止观察；只在succeeded调用onResult，避免失败预览用于破坏性动作；显示结果做敏感键/常见密钥模式脱敏。
6. `DevelopmentDistributionView.swift`：`DevelopmentDistributionView(projectID: String)`；检查、target选择、独立release构建、原始产物选择/分享、digest-bound repository publish、tag/commit-bound Release。
7. `DevelopmentDistributionArtifacts.swift`：只读安全manifest/Builds/artifacts；Release配置筛选、每target当前版本最新产物、canonical范围和SHA256验证、发布状态。没有伪造artifact-list操作。
8. `DevelopmentDistributionRepositoryView.swift`：`DevelopmentDistributionRepositoryView()`；6个distribution原操作中的list/create/link/update(link overwrite)/unlink设置入口，另外publish/release在项目页；组织/仓库读取、public源创建、链接/更新/解绑确认。
9. `DevelopmentDistributionRepositoryCardView.swift`：二维码`irisin://repository/add?url=…`，改标题/选或移除图标、Photos添加、外开Irisin；仅卡片样式（非秘密）及共享digest写UserDefaults。

## 主线程需接的部分

- 将上述9个文件纳入iOS target（若项目使用目录自动发现只需检查构建清单）。导航入口：项目→`DevelopmentGitView(projectID:)`、项目→`DevelopmentDistributionView(projectID:)`、全局Git→`DevelopmentGitSettingsView()`；发布源可从全局Git设置补一个NavigationLink到`DevelopmentDistributionRepositoryView()`。
- 依赖既定`DevelopmentAPI.send<R:OperationRequest>`与`sendRaw(operation:payload:)`。所有请求继续通过runtime审批；UI未直连daemon、未调用shell、未篡改原协议。
- **当前观察到的阻塞1：命名空间必须统一。** 约01:49复核时，`DataFolder.bundleIdentifier`已改为`com.zengniu.minis.devkit`，而`DevelopmentRuntime.send`仍guard `DataFolder.bundleIdentifier == "dev.openminis.devkit"`、旧service/entitlement。主线程正在改命名空间，请确保全部同步，否则所有UI会如实返回namespace_mismatch。
- **当前观察到的阻塞2：external workspace构建。** 原`projectCheck`对合法workspace返回`buildSystem=external`、没有descriptionDigests；当前runtime buildStart仍硬要求digest，会拒绝脚本构建。需要主线程按原external脚本安全语义单独绑定/审批，不能为通过UI伪造digest；本UI不绕过该门槛。
- 原生无build-artifact-list wire。本UI复用原产品做法，在隔离DataFolder下读取manifest与Builds/artifacts，并重新hash；若主线程要求所有本机读取也走facade，需要加**只读、限目录**桥接而不是伪造原操作。现有6distribution/23Git均无需descriptor；分享原始deb用系统share sheet。其他SDK/transfer导入descriptor不是这9文件的依赖。
- 创建/导入/源clone任务结束后，外层项目目录可在页面返回时刷新（本UI自己的包/源已刷新）。主线程全局侧栏的“新项目成功选中”由项目/聊天协调器负责；Git clone任务返回projectName/projectID可作为选择依据，不能把打开UI当创建成功。
- 取消观察不会取消提交；如果提交超时结果未知，不自动重发。重新连接同一handle可继续；任务在应用重启后的全局发现/恢复仍由主线程task store提供。
- Info.plist需要已有或加入`NSPhotoLibraryAddUsageDescription`（卡片保存Photos）；若不开放照片功能可隐藏该按钮而非假成功。

## 安全与协议字段

- gitClone=`url,branch,projectName`；gitCloneInto=`projectID,url,branch?`。
- force push先gitFetch(branch明确)拿`result.comparison`，再`forceWithLease={expectedCommit:remote,localCommit:local}`；不提供裸force。
- squash preview=`projectID,preview:true,base?或count?`；execute=`projectID,base,expectedHead,message,preview:false`。
- reset preview=`projectID,remote,branch?`；execute绑定`expectedRemoteCommit,expectedHead?,expectedURL,branch,remote`，原生先备份。
- distributionPublish显式提供`files,digests,repository`；Release显式提供`projectID,repository,files,digests,tag,commit,notes?`，不把可选digest省略。
- Credential token仅SecureField→GitCredentialSetRequest→原生keychain；设备码token只在当前异步流程内；错误不回显credential response；没有@AppStorage密钥、项目落盘、print请求。runtime自身也必须保持敏感字段脱敏后才向审批/日志展示。

## 已完成的验证与未验证范围

运行：`python3 /var/minis/workspace/research/check_git_distribution.py`。

结果：9文件Swift语法树0 ERROR/缺失节点；23/23 Git + 6/6 Distribution覆盖，无缺项；SecureField、afterSeq/finished、lease与预览绑定静态断言通过。输出`research/development-git-distribution-static-check.json`。

**没有swiftc/Xcode/iOS SDK；没有做语义编译、链接或真机网络/签名验收，不能宣称通过。** 仍需Xcode检查SwiftUI类型推导/Actor、target membership、签名服务接通，以及iOS16真机逐动作验收。研究清单在`research/apelin-feature-parity.md`。
