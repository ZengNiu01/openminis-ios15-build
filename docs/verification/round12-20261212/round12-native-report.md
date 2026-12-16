# 1.15.11 原生执行、权限及动态工具接线最终交接

主功能与追加任务已完成生产代码接线。本报告包含前一轮结果及本轮追加内容；没有打包，没有做Xcode、Swift类型检查或设备测试。

## 本轮追加完成

### 动态ToolHost，无第二模型

新增 src/ios/DevelopmentKit/DevelopmentNativeToolHosts.swift，DevelopmentRuntime.swift 已分流 DevelopmentNativeToolHosts.names 到 .shared.execute。

开放三个操作：
- toolHostOpen：只接受id；原生host读取真实已安装agent-tools manifest，校验ID、可执行文件和进程身份后返回真实sessionID及tools。
- toolHostCall：只接受sessionID/tool/arguments/timeoutSeconds。sessionID必须由相同捕获caller在当前runtime打开，tool必须是该次Open返回的工具名；arguments必须是JSON对象，保留原始manifest schema。原生ToolHostClient既有ToolSchemaValidator会按manifest校验参数，未绕过、替换或压平schema。
- toolHostClose：只接受sessionID，须同caller归属；发送前撤销本地会话句柄，避免未知关闭结果后继续使用或自动重发。

会话按DevelopmentCaller绑定，有每caller 16会话上限和opening预留；同session的Call/Close互斥，防止并发重复提交。没有provider/account查询，也不启动模型worker。严格模式Open/Call有精确确认；system风险工具在宽松模式确认，Full依保存设置；screen开关开启时对system或可识别屏幕命令保守逐次确认。没有将ToolHost操作加入safeReads，避免断线自动重放有副作用调用。

重要发现：ExtensionListRequest/Response实际是项目模板扩展目录，DevelopmentExtensionKind不包含agent-tool，不能用extensionList判断动态工具ID是否真实存在。本实现由原生ToolHostSessions.open调用ToolManifestValidator.validate作为实际安装manifest的权威来源；Open返回真实tools列表、risk和原始schema。schema说明明确要求实际安装manifest ID，不能猜测。

附件限制明确返回：当前无输入附件版，input及attachments字段拒绝。输出附件描述符对应关系会校验；文本、错误及附件元数据正常返回，但不交付附件字节，返回attachmentDelivery.bytesDelivered=false、metadataOnly/count/message，并在Open返回inputAttachmentsSupported=false/outputAttachmentBytesSupported=false。附件描述符在响应结束后关闭，不提供虚假的可访问路径。不能通过重放有副作用Call补取附件。

### 无projectID的首次工作目录

NativeExecution.swift不再在dataFolder.root尚未创建时直接失败。根目录存在时要求lstat是普通目录并canonical resolve；仅ENOENT时回退到真实host.home，且确认它是目录。其他错误或symlink等异常拒绝。没有mkdir、ProjectCreateRequest、项目注册或清单写入，不创建假项目或root-owned Documents。仍使用既有ResolvedProject结构作为共享执行环境API所需的临时内存上下文；isTemporary保持true，不绑定项目工具链。

## 主线程必须接入的schema接口

不要更改这个helper暴露的字段语义；本代理未修改DevelopmentOperations.swift。

在DevelopmentOperations.schema允许条件加入 DevelopmentNativeToolHosts.names.contains(name)，并追加：

rows += DevelopmentNativeToolHosts.schema().filter { name == nil || $0["operation"] as? String == name }

具体接口：
- DevelopmentNativeToolHosts.names: Set<String>
- DevelopmentNativeToolHosts.schema() -> [[String: Any]]
- DevelopmentNativeToolHosts.shared.execute(_ name:String, fields:[String:JSONValue], input:OwnedDescriptor?, ticket:MinisDevRequest, send: @Sendable (AppOperation,JSONValue,[OwnedDescriptor]) async throws -> (JSONValue,[OwnedDescriptor])) async throws -> Any

runtime分流已经完成。不要将toolHostCall误列为只读。Open返回sessionID/tools，Call返回response及attachmentDelivery，Close返回Acknowledged。源文件位于现有DevelopmentKit文件系统同步组，无需本代理改project.pbxproj。

## 保留的主功能

- DevelopmentRuntime：nativeRunStart/Attach/Cancel/List先分流独立helper，输入描述符透传。safeReads包含nativeRunAttach/nativeRunList/installedPackageList/nativeFileRead；checkInput支持installPackage.input?.index及nativeFileRead.input.index，必须唯一槽0；安装附件须artifactID=input。
- DevelopmentNativeExecution：工具JSON只允许executionID/projectID/spec/workingDirectory/timeoutSeconds/asRoot/input；真实callerSessionID、mode、operationConfirmed、ownerVerified由应用注入。严格普通脚本逐次确认，严格/宽松root单次精确确认+owner验证，Full使用用户验证保存偏好；ScreenConsent独立生效，不依赖provider。
- DevelopmentNativePermissions：读取agent.permissionMode默认relaxed、agent.asksBeforeScreen默认true；审批await后检查设置快照。
- DevelopmentAgentSessions：仅明确另开模型代理时选择provider；启动使用保存mode/screen值；strict/relaxed root单次确认owner，Full按保存偏好，屏幕独立。最终没有Full降级relaxed的中间实现。
- ApprovalGate：明确“卸载/移除 包ID或唯一准确名称”的一次性绑定授权，错目标不消费；runtime先读取完整真实设备包列表并验证ID/版本/removable，名称不得重复或碰撞另一个包ID。finishInstruction及撤销会清理目标授权。
- NativeExecution：host.registry持久task；UUID规范化、sortedKeys稳定指纹、sid+UUID去重，命令/文件变化拒绝复用；终态不重放，无nativeRun resumer。停止计数在发布句柄前捕获，取消后错误保留cancelled；nil/manual只访问manual任务。
- AgentHandler：nativeRun严格APP only，attach/cancel归属校验、list按sid过滤；既有agentRunCode依旧仅会话自己的worker可调。
- AgentRunCode：原附件不复制，先F_DUPFD_CLOEXEC到>=64，先安装stdout/stderr再安装stdin/FD3；MINIS_INPUT_PATH=/dev/fd/3，执行闭包冻结环境数组。
- 权限设置说明已对应三种模式及独立屏幕开关。

Gate可测试接口保持：RemovalTarget(packageID:String,displayName:String?)；requiresPrompt(operation:String,ticket:MinisDevRequest,removalTarget:RemovalTarget?=nil)。displayName只能在完整真实列表确认唯一后传入。

## 实际验证与已知旧测试差异

执行 python3 /var/minis/workspace/round12-native-wiring-check.py，最终39项全部通过：10个Swift文件tree-sitter解析、28条源码接线/归属/schema/权限/无假项目创建契约、1个实际Linux POSIX输入探针。输出保存在 /var/minis/workspace/round12-native-wiring-results.json。

POSIX探针真实启动子进程验证高位FD与相同安装顺序：NUL及0xff原始字节完整读回，stdin/FD3的dev+inode相同，stdout/stderr管道正常。这是Linux探针，不代表Darwin设备验证。AgentRunCode既有@_silgen_name无函数体声明是tree-sitter限制，仅在测试解析字符串中补临时空体，生产声明未改。

前轮实际检查：sh Scripts/check-checklist.sh CHECKLIST.md通过，51项均勾选。test_root_authorization.py为24/25通过，旧test_closed_keys_and_owned_session仍强制源码写死.confirm/true，与保存设置要求冲突。test_attachment_native_build.py为17/19通过，旧整行审批匹配因新增removeInstalledPackage变化，另一项依赖主线程提示词/映射变动；未修改旧测试。相应日志和结果仍保留。

当前无Swift编译器，以上不能代替Swift类型检查、Xcode构建、原生ToolHost真实扩展进程调用或真机验证。剩余明确缺口为ToolHost输入附件与输出附件字节交付，以及没有独立agent-tools发现列表API（Open校验真实manifest并返回工具）。协议、目录schema/清单、文件输入打开、安装桥接、提示词和打包由主线程负责。
