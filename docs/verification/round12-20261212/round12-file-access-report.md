# Round 12 原生文件直接访问报告

已完成本分工源码修改；未打包、未改版本。基线 1.15.10，供主线程集成至 1.15.11。最新要求下保留 nativeRunStart 的 input slot 0 接线；权限模式与 root 授权由主线程负责。

## 修改范围

| 文件 | 改动 |
| --- | --- |
| src/ios/DevelopmentKit/DevelopmentNativeInput.swift | 新增 nativeFileRead、installPackage、nativeRunStart 的输入策略；先验证工具 JSON 白名单，再打开原文件。input 必须严格为 `{index:0}`，拒绝额外嵌套键、其它槽及路径/描述符不匹配。installPackage 按 InstallPackageRequest.input?.index 解码。nativeRunStart 只读 input，不在注入宿主身份前解码完整 host request。 |
| src/ios/DevelopmentKit/DevelopmentSessionInput.swift | 捕获同一 ticket/sid/fsContext 的 workspace、attachments、offloads、browser 四个 router anchor；只读打开原文件。分页读允许 Int64 大文件，导入/安装/运行保留既有 2 GiB 上限。 |
| src/ios/DevelopmentKit/DevelopmentInputScope.c/.h | 新增 minis_dev_open_session_input 四目录接口，保留旧两目录 ABI。继续从受信 Library root 逐级 openat(O_NOFOLLOW)，验证实际打开路径、普通文件、单链接、大小；不新增复制。 |
| DevKit/Apelin/Packages/ApelinKit/Sources/ApelinProtocol/Operations/Files.swift | 新增 NativeFileReadEncoding、NativeFileReadRequest、NativeFileReadResponse，以及 ApelinService.nativeFileRead(_:input:)。 |
| DevKit/Apelin/Apelind/Dispatch/FilesHandler.swift | 新增 nativeFileRead 的 APP-only descriptor 读取实现；验证唯一 index 0、FD 只读、普通文件单链接、offset/length，pread 分页，fstat 前后验证，返回 text/base64，无 host path。 |
| DevKit/Apelin/Packages/ApelinKit/Sources/ApelinEnvironment/SourceArchiveImport.swift | 优先 fclonefileat 从授权源 FD 创建独立 APFS COW 快照；仅不支持/跨卷等可回退错误走原 1 MiB 缓冲复制。克隆与复制共用原文件前后版本验证，验证/解压仍读取同一个私有 snapshot FD；失败只清理本次创建的快照，不覆盖已存在目标。 |

EnvironmentWorker.swift 仅审计未改；未新增 DevelopmentNativeFileRead.swift，因此无需额外 Xcode source 文件接入。本分工未改 DevelopmentRuntime、DevelopmentOperations、AgentHandler、AgentRunCode、NativeExecution、安装桥接、提示词、版本或打包文件。

## 主线程接线契约

Operation 名 `nativeFileRead`；request type `NativeFileReadRequest`；response type `NativeFileReadResponse`；domain `.files`。

协议与 FilesHandler 已写好。主线程需完成/核对：

1. AppOperation 加 case、requestType、domain。18:05 检查已看到主线程加入这些映射。
2. DevelopmentOperations 添加 entry，allowed keys 精确为 `input offset length encoding`；mutates 返回 false；加入只读调用的权限分类（若 runtime 维护独立只读名单也需加入）。
3. runtime/checkInput 新增 nativeFileRead：必须 input.index == 0，且 present == true；installPackage 使用 input?.index，与 input_path 是否存在严格对应；nativeRunStart 保留局部 input 策略。现有 sendUntyped 已能透传 descriptor；可直接沿既有通用 dispatch，不必新增搬运逻辑。也可用 service.nativeFileRead(typed,input:fd)，JSON 编码响应即可。
4. CallerPolicy 只允许 app。当前策略 app 默认允许，worker 显式集合不含新操作，无需扩大任何 worker 集合；FilesHandler 另有 caller == .app 防线。
5. 安装 bridge 直接消费原 FD，只保留 root 私有摘要/包校验暂存，不提前复制到 dataFolder。本文件已配合 `artifactID:"input", digest:"<sha256>", input:{index:0}`。

请求示例（input_path 是工具外层字段，不进入 typed JSON）：

```json
{"input":{"index":0},"offset":0,"length":65536,"encoding":"text"}
```

input_path 可为当前会话 `/var/minis/workspace/...`、`/var/minis/attachments/...`、`/var/minis/offloads/...`、`/var/minis/browser/...` 的确切文件路径或其 router 已授权宿主路径。来源必须仍是同一个发起会话。

默认 offset=0、length=65536、encoding=text；length 强制 1...262144，offset >=0 且 <=Int64.max-length。host 再次验证全部边界，不依赖 app 校验。大于 2 GiB 的文件可分页读，未放大单页内存。

响应字段为 offset、bytesRead、nextOffset、size、eof、encoding，以及 text/base64 恰好一项；不返回宿主路径、设备 inode 标识或其它范围内容。text 为严格 UTF-8，若范围截断多字节字符或文件为二进制，要求用 base64 重读相同字节范围，不悄悄替换字符。到 EOF 返回剩余范围，越过 EOF 返回 0 字节。pread 保留共享 FD 原偏移。

nativeRunStart 工具字段白名单为 `executionID projectID spec workingDirectory timeoutSeconds asRoot input`。executionID 是现有工具幂等 UUID；callerSessionID、permissionMode、operationConfirmed、ownerVerified 仍禁止来自工具 JSON，留给 runtime 注入。

## 测试实证

未运行旧测试，独立测试全部放在 /var/minis/workspace/，不改工程旧测试。

- round12-file-access-test.py：实际编译并调用生产 DevelopmentInputScope.c（cc -shared -fPIC -Wall -Wextra -Werror -std=c11 -D_GNU_SOURCE），98 项断言通过。四目录 guest/host 拼写都打开原始 dev/inode；FD 只读/CLOEXEC；读前后目录集合完全相同，无输入复制或临时文件；262144 字节页内容准确；pread 后原 offset 不变；尾页/EOF 正确；跨会话宿主路径、穿越、点/双斜线/尾斜线、相似前缀、外部路径、shared/memory/skills/mounts、符号链接、硬链接、符号链接 bucket 被拒绝；原文件 rename/replacement 后 FD 继续读取原 inode。3 GiB 稀疏文件保持导入 2 GiB 拒绝策略，分页允许且尾部内容准确。旧两目录 ABI 可用。
- round12-snapshot-test.py：13 项行为验证通过。当前 Linux 环境验证精确复制回退、独立 inode、0600、源 FD offset 不变、源文件后续修改不影响快照、目标已存在不覆盖。该脚本为快照策略的 portable 行为参考，不是生产 Swift 快照执行；在 Darwin 可调用实际 fclonefileat。此次没有执行 APFS 分支。
- round12-file-access-syntax.py：tree-sitter-swift 对本分工 5 个 Swift 文件无语法错误。生产 C 另通过 -Wall -Wextra -Werror -fsyntax-only。
- 实测结果为 round12-file-access-test-results.json、round12-snapshot-test-results.json、round12-file-access-syntax.json。

## 已有存储路径审计

SDKManager.prepare(.file) 保留 OwnedDescriptor，run 直接将 `.descriptor(rawValue)` 送 ArchiveExtractor；SDKStore.register 使用 rename 发布已检查树和注册记录，不重新复制附件或解包树。inboxFolder 的目录复制是现有一致性策略，此轮不修改。

TransferService.input(.file) 保留 OwnedDescriptor 并直接构造 ArchiveExtractor.Input.descriptor；ProjectTransfer 使用 exclusive rename 发布完成树。EnvironmentWorker 对 SDK/sourceArchive/Transfer 传递 request.descriptors，无先复制到 app dataFolder 的新增步骤。归档提取本身仍需生成输出树，源码归档仍需一致性快照；APFS clone 降低快照物理复制成本，不改变验证/提取同快照原则。

## 设备缺口与权限边界

当前 Linux/iSH 环境无 Swift Apple SDK typecheck、iOS/XPC/SCM_RIGHTS 实际联调、Darwin F_GETPATH 测试和 APFS fclonefileat 物理块占用实测；这些必须由主线程 Apple 构建/真机验证。特别应验证只读源文件 APFS clone、ENOTSUP/EXDEV 回退、并发改写后冲突响应、严格 UTF-8 边界、FD 生命周期及读操作完整链路。tree-sitter 通过仅代表语法检查。

FIFO 创建在当前共享文件系统返回 EPERM，该项已跳过，未声称 FIFO 动态实测通过；生产 C 仍使用 O_NONBLOCK 并拒绝非普通文件。

本轮只开放当前会话四目录；不扩展 shared/memory/skills、其它会话、全盘或 secret 配置。外部 mounts 未接入，因为此范围内没有可供原生端验证真实用户授权的可信 mount API，不以猜测路径代替授权。单页 fstat 前后检查用于检测读取期间变化，多次分页间不是整文件原子快照；需要稳定归档导入时继续使用私有快照。
