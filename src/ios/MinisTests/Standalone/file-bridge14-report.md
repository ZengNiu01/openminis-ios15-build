# File bridge 14：Apelin 原生输出桥接审计报告

**结论：本轮未改动原生协议/runtime/daemon handler。** 当前实现没有受控的原生文件输出通道；把 daemon 路径直接伪装成 `minis://workspace/...` 会违反真实 sid 路由，新增未经 app 打开的 `hostPath` 则构成越权/跨会话风险。因此只新增本审计脚本与报告，没有做一半 FD 协议或声称修好了文件展示。测试路径：`src/ios/MinisTests/Standalone/test-file-bridge14.py`。

## 已证实的源码事实

- `DevelopmentNativeExecution.execute` 的 `nativeRunStart` 字段白名单为 `executionID/projectID/spec/workingDirectory/timeoutSeconds/asRoot/input`；只有可选 input descriptor 被发给 daemon。App 注入真实 `callerSessionID` 和 permission/confirmation 字段，不接受模型提交的 host identity。提交后 runtime 还要求 daemon 不返回 descriptor。
- `DevelopmentNativeInput` 只允许 `{index:0}` input descriptor，并在当前真实会话路径上打开输入。`NativeFileRead` 是 app 已打开只读文件 descriptor 的分页读取（至多 262144 byte/page），并非反向向 daemon 暴露任意设备路径的接口。
- `AgentHandler.nativeRun` 只允许 start 带 descriptor；`NativeExecution.start` 目前只校验一个只读普通输入文件。执行任务先持久化执行 UUID/fingerprint/neverReplay，再 spawn；结果只作为任务事件里的 Codable `AgentRunCodeResult` 交付，不携带文件句柄或文件引用。
- `AgentRunCode` 把 input 复制到 stdin 与 FD3，stdout/stderr 分别有 256 KiB 上限；没有 FD4、`FILE_OUTPUT` staging、文件大小摘要或 artifact 输出协议。日志因此仅是有界文本结果，不是可导入文件。
- `MinisFsRouter` 的有效映射是 `/var/minis/{workspace,attachments,offloads,browser}/...` → `AIChatViewModel.minisPersistentBase/<真实sid>/<bucket>/...`。它不是 daemon 的 `/tmp`，也不允许换成全局 workspace。URL handler 的 `minis://workspace/...` 语义由现有 chat file renderer 消费；正确的最终 URL 必须指向 app 当前会话 router 所管理、确实存在的 workspace 文件。

## `/tmp` 症状核验

源码**不能证实所有产物都落在 daemon `/tmp`**：无 `projectID` 时 native execution 的 project path 是已存在的 Apelin data folder，否则是 mobile home；`workingDirectory` 默认 `.`，相对目录在该 project path 下校验解析。执行环境将 `TMPDIR` 设为 bootstrap 的 `var/tmp`，并未设置成 Minis per-sid 路径。脚本仍可自行把文件写入 `/tmp` 或其它路径，但当前返回值没有为这些文件提供 descriptor/import 机制。因此证据支持的根因是“原生命令输出无可控文件传输/导入桥”，不是笼统的“daemon 所有输出默认在 `/tmp`”。设备现场的具体产物路径尚未验证。

## 为什么没有直接加 FD4

FD4 的安全实现不是只在 spawn 上加一次 `dup2`：至少还需要同步更新 Codable request/descriptor slot、app runtime 根据 `ticket.sessionID` 创建 sid 内 staging 文件并独占打开 writable FD、daemon handler 对 descriptor 数量和写模式/普通文件/大小上限做强校验、spawn 传 FD4、任务终态等待 writer 退出后验证长度/SHA-256（需要协议能约束或传递摘要）、`fsync`，以及 app 侧失败清理和原子导入 workspace。还要把输出目标名加入既有 execution fingerprint，避免相同 executionID 的重复请求把写权限绑定到另一目标；已提交任务仍只能 attach/list，绝不能重放。

现协议的 app request `input` slot 和 input-only `DevelopmentNativeInput` 会拒绝新增输出描述字段；daemon任务结果没有回传 FD，且 app runner/helper 调用路径没有可直接采用的 output writer 生命周期。修改此处必须跨越当前明确授权的“协议/DevelopmentRuntime helper/必要 handler/schema”范围，需动到 runner 的 descriptor-spawn 与任务终态桥接代码；仅改 schema/helper 会变成假能力。未加 `hostPath` 参数，不接受 `..`/会话号/任意绝对路径来自工具 JSON，也未改成共享根目录。

## 验证

执行：`python3 src/ios/MinisTests/Standalone/test-file-bridge14.py`

结果：8 条源码契约检查通过；真实 POSIX 临时目录实验通过 FD4 子进程写入（276480 bytes）、SHA-256 `e25dae39519c4b0c540dbd623ee2126c6841d632af758555906df6c4de8abd5d`、`O_EXCL`、原子 rename 和两个 sid 目录隔离检查。该实验只证明 Linux/POSIX descriptor/file primitive，**不是 iOS/Apelin daemon、app runtime、Minis 内置浏览器或设备验证**。未运行 Apple SDK typecheck 或真实设备测试。

## 后续实现的安全边界

由 app 用 `ticket.sessionID`（chat 调用者真实 sid；手动调用应明确定义策略）查询既有 router 输出目标；优先在该 sid 的 `attachments/upload` 创建唯一私有 staging 文件，再由 app 持有的 writable descriptor 作为协议 output slot 传给 `nativeRunStart`，daemon FD4 单次写入。不从工具 JSON接收 sid 或 host path；仅接受 basename、扩展名 allowlist 和配置上限（默认 50 MiB）。daemon 检查 descriptor 是可写普通文件、只允许一个 output descriptor；app 创建时 `O_CREAT|O_EXCL|O_NOFOLLOW`，等待终态后校验大小、SHA-256（ZIP可另校 CRC）、`fsync` 并 atomic rename；任何失败清除 staging。把输出定义和目标名纳入持久化 fingerprint，重复 executionID 返回原任务而不再 spawn/写入。app 再由该 sid 的 host/router 导入 workspace，并只返回现有解析器可读的 `minis://workspace/<percent-encoded basename>` file reference；不要改写全局 `minis://` scheme。

跨会话继续维持 `MinisFsRouter` 的 `<sid>/<bucket>` 隔离。需要分享给另一会话时，走 app 明确授权的复制/附件分享流程，不能把 native daemon 目录、全局 `/var/minis/workspace` 或新建 project 当作绕路。
