# 聊天附件直达 Apelin 原生导入与环境修复

本次在最新 root-round3 完整主树直接修改，保留旧包基线 SHA256 `57a7fcaa56edd5cbfed549fc908e962b35ca40ffe037a0610b3b5e6954cc8785`。普通导入/构建仍使用当前 Minis 模型和 typed 原生工具，不另启需要 provider 凭据的原生 agent。root / 手机控制保持原单次确认及所有者验证规则。

## 可用流程

1. `apelin_native(operation:"attachmentList",json:"{}")` 返回本会话用户消息中的 AttachmentMeta：准确 path、size、name、message_id、modified，最新消息优先，最多200条，排除粘贴文本卡。它不扫描磁盘、不猜文件、不拿模板代替源码。优先使用用户消息已经给出的准确路径；此入口是聊天工具内的内存元数据入口，CLI没有这份内存列表。
2. `apelin_native` 新增可选 `input_path`。真实 SID 由当前会话与 MinisFsRouter 的 context 绑定，核对 ticket.sessionID 后使用 `DevelopmentSessionInput.open` 的生产安全打开器。CLI与聊天共用 `DevelopmentNativeInput`：JSON必须是对象；toolchainSetup(package)、sdkImport(file)、transferInspect(file)、transferImport(file)及sourceArchiveImport(source.index)必须且仅能引用descriptor 0。没有descriptor来源时拒绝input，缺失input或槽位非0也拒绝。没有通用宿主路径读写入口。
3. 普通源码 ZIP 调 `sourceArchiveImport`，真实示例：

```json
{
  "operation": "sourceArchiveImport",
  "json": "{\"source\":{\"index\":0},\"fileName\":\"UserSource.zip\",\"projectName\":\"Imported User Source\"}",
  "input_path": "/var/minis/attachments/uploads/UserSource.zip",
  "tool_title": "导入用户指定源码"
}
```

示例路径必须换为本会话实际附件，不得据此猜测同名文件。返回TaskHandle后使用environmentAttach读取真实成功/失败终态。成功state.result.sourceArchive返回projectID/name/path/sourceRoot/entries/detectedFiles/buildState/missing，原始内容在新工作区的`Source/`。任务归属持久记录到真实发起SID；只有发起会话可绑定，只有成功终态可绑定；期间会话项目绑定已变化时保留新绑定并返回bound:false，避免迟到结果覆盖用户后续选择。手动开发中心可以查看任务，不收养聊天项目。服务重启不自动重放导入，需先对账task/projectList。
4. 新工作区使用上游`ProjectStore.createEmpty`创建真实身份，私有暂存完成后`RENAME_EXCL`发布到原生Projects目录。同名项目拒绝，既有项目不覆盖。上传原manifest逐字节保留在Source/，只生成上游空工作区身份文件，不生成SDK、build/external脚本配方，也不执行上传脚本、Git hooks或Package.swift。
5. 检测apelin-project.json、Makefile/makefile/GNUmakefile、Package.swift、CMakeLists.txt、package.json，返回准确相对路径供projectFileRead继续审查。当前明确返回`sourceImportedNeedsBuildConfiguration`。这是可用的源码导入，并不承诺普通ZIP自动编译：Theos/Makefile/SwiftPM没有通用自动转换或自动安装。需要读取原始构建定义、配置真实且经审查的build/external声明以及原生工具链/SDK；环境就绪后可继续现有projectCheck → buildStart → buildAttach到终态。不得仅据检测标记宣称已构建。

## 安全与格式边界

普通ZIP不冒用transferImport/Inspect。上游transfer是首成员manifest.json、payload列表、SHA256、专用.apetc/.apesdk/.apeproj的zstd tar。

源码导入只在现有mobile环境worker执行：单链接常规输入最多2GiB，流式复制私有快照，核对复制前后size/mtime/ctime；校验与解压读取同一快照。最多512MiB展开数据、100000个解压树节点（含隐式目录）、深度64、最多1000个构建标记。ZIP目录格式实际最多65534个显式成员；空ZIP、ZIP64、多卷、加密、预置可执行数据、未知扩展字段、非UTF8名称、NUL/control/反斜杠/盘符路径明确拒绝。源ZIP仅支持stored/deflate常规成员、stored且不超过4096字节的相对UTF8符号链接；压缩链接需重新导出。已知普通时间/uid-gid扩展可接受，路径覆盖/Unix替代链接扩展拒绝。

原始中央目录和局部名称/flags/method/size/CRC/data descriptor一致；局部成员连续排列，无重复规范化路径、重叠或未列出间隙。生产ArchiveExtractor逐项O_EXCL|O_NOFOLLOW写入，检查父目录不是链接，限制声明及实际展开字节，source模式下警告也拒绝。解压后复用TransferTree对相对链接链与循环做边界验证；硬链接与设备/FIFO/socket拒绝。原SDK解压策略默认保持原行为，sourceZIP严格策略仅用于此入口。

## 工具链设备错误与界面修复

用户截图e0aac11df2fc62a0628621ae0931f9b6.png实际显示UIKit创建失败：`No toolchain is set up. Set up a toolchain first. [conflict]`，request `07ea12ea-6a56-4015-9444-3592c08d98ff`。这是设备真实错误证据；不据此把此前卡死/资源增长归为同因。

ProjectStore创建取values.toolchainID，未指定时EnvironmentRegistry.defaultToolchainID实际取registry.defaultID，否则注册表首条ID。因此该错误意味着当时未取得任何此类ID，不只是忘点默认。SDK没有全局默认，选择兼容工具链的最新已登记SDK。

环境页顶部新增“新项目工具链 · 安装与默认入口”，区分尚未读取、读取失败、确实空记录；没有记录时显著提示先安装/导入以及等待真实任务与自检结果，有记录时直接列“设为新项目默认：CLT…”按钮并展示真实默认/首条回退。不能用页面版本排序代替注册表首条。创建错误旁加安装/导入/默认选择直达链接，并保留原生全文、code、request_id。详情“设为新项目默认”直接调用原生操作并刷新，不再出现多余的“交由runtime确认”。不迁移独立Apelin数据、不编造默认、不跳过创建门禁。

## 验证与限制

初次273项累计回归全通过。新增18项源码契约/输入矩阵/绑定行为模型覆盖输入工具、SID、元数据、协议到worker全链、解压安全关键分支、无脚本执行和默认入口；首次仅因测试匹配注释措辞不一致失败，保留初次日志，修正后18项通过。加入8项直接调用真实Swift importer/extractor的SourceArchiveTests，并补齐ApelinService穷尽接口行；这些Swift测试需要macOS原生package harness，此Linux环境没有swift/swiftc/Xcode/Apple SDK，未执行，不能作为设备成功证据。

完整回归最终结果及两路追加修复（限流重试、工具压缩失败继续）在同目录验证日志和最终VERIFICATION.json记录。Swift tree-sitter只检查语法，已有两项精确baseline parser限制单独列出；不是Swift语义编译。未执行本轮累计iOS编译/链接、原生XPC/launchd/entitlement、设备ZIP导入/真实SDK工具链构建、UI导航及两种bootstrap设备复测。保留所有真实原生诊断，未宣称普通ZIP自动构建全支持。

打包使用独立脚本，不覆盖旧ZIP；CLOUD与完整交付inventory在全部修改完成后重建，逐成员SHA256/CRC/Unix mode/type/link目标/成员集合验证，两个inventory文件自身SHA另由外部交付清单记录，避免自引用摘要。交付目录为`/var/minis/shared/minis-apelin/attachment-native-build-20261209/`。

## 同包追加修复与最终实测记录

本包包含限流专项生产修改（Fallback、AgentLoop、Providers/LLMError）及全部证据：同一请求/模型的握手与消费流共享最多5次重试预算，每次等待5秒；真正完整有内容成功后计数归零，lazy/空/部分失败不提前归零；明确排除quota/billing等非限流。19项Python模型/源码检查通过，不能视为真实provider网络测试。

同时包含工具次数压缩失败恢复的7个生产文件及说明/夹具：阈值摘要未产生新marker时返回false继续当前会话，按SID抑制重复自动压缩，手动或重新选模式可再试，成功清理；保留history/queue与已提交工具，不建新会话；新版/旧版/顶部错误均有滚动全文与复制入口，旧尾部Code1专用resume保持已提交工具。15条生产不变量检查与8个Swift语法树解析通过；真实Swift控制流夹具SKIP（无swiftc），不是已执行通过。详见两路独立验证目录。

统一累计入口最终完成291项（原273+附件18），0失败；round2 4、round3 8、独立复核6、限流19及压缩15分别完成验证。总入口的原工具次数测试仍通过；没有用删除旧失败测试来替代回归。源码ZIP的8个真实Swift导入夹具仍明确未执行。最终全包校验结果以交付目录VERIFICATION.json为准。
