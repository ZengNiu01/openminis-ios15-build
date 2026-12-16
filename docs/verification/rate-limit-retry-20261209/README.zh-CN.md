# 限流固定 5 秒自动重试验证（2026-12-09）

本次仅修改：

- `src/ios/Agent/Chat/AIChatViewModel+Fallback.swift`
- `src/ios/Agent/Chat/AIChatViewModel+AgentLoop.swift`
- `src/ios/Providers/LLMError.swift`
- 本验证目录。

未修改附件入口、ConcurrentTools、SystemPrompt 文件、环境 UI、打包脚本或 `AIChatViewModel.swift`；未生成源码 ZIP。ToolCountCompaction/压缩失败保持原错误分类，不加入限流处理。

## 行为

`LLMError.rateLimited` 和带明确机器码 `rate_limit_exceeded` / `rate_limit_error` 的 transient/provider 错误先在同一模型、同一请求上固定等待 5 秒后重试。初始发送之外最多 5 次，即连续失败的发送时间为 0、5、10、15、20、25 秒（不计每次请求本身耗时）；之后才走原有分组 fallback 或最终错误/手动重试。`.always` 也必须先用完此预算。

握手错误与 lazy stream 消费错误共用 `ChatRateLimitRetryState`，该对象只属于当前 agent loop 的模型请求，按 entry 分开记录。它不存入 VM、全局单例或会话静态变量。outer autoRetry / group fallback 复用同一引用：第五次重试仍失败后，外层再次进入同一 entry 只抛原错误，不再发第七个请求；备用 entry 使用自身预算。手动重试/下一轮请求创建新状态。

成功采用保守定义：流被完整消费、没有中断，且有文本、工具条目或 reasoning 内容。仅拿到 AsyncThrowingStream wrapper、元数据、空流或收到部分输出后又抛 429 不清零，避免无限续杯。成功后删除该 entry 的计数与限流错误，下次重新从第 1 次开始。

状态记录实际握手请求快照（provider/entry、messages、system prompt、tools、maxTokens、thinkingLevel）。流消费恢复使用原快照，不重新构造 history，不重跑 agent/tool loop。仅清除 `committedBlockCount` 之后的未提交流尾部，保留之前提交的文本、工具结果及已完成尾部工具结果；继续以稳定消息 UUID 重新定位索引。现有 pendingModelSwitch binding 保护和供应商移除/禁用可用性检查保留；限流等待期间不自动改为其他模型请求。已有普通网络重试中显式切模型的处理保留。

倒计时使用可取消 `Task.sleep`，每秒和实际请求前再次检查取消；停止后清除 autoRetryAttempt、autoRetryCountdown 和临时错误，不发送迟到请求。等待后还检查消息仍存在以及 provider 仍可用。UI 使用中文临时提示并复用 RetryLog 的 attempt/maxAttempts/delaySeconds。

`LLMError.isRetryable` 未改；400/401、配额耗尽、压缩失败不因全局分类变化而进入 5 秒重试。明确排除 `insufficient_quota`、`quota_exceeded`、`billing_hard_limit_reached`，不按通用 quota/429 文本模糊匹配。OpenAI Responses 原有 `[rate_limit_exceeded] ...` transient 现可走固定限流预算，无需修改 provider 文件。

## 验证命令与结果

```sh
python3 docs/verification/rate-limit-retry-20261209/test_rate_limit_retry.py -v
```

结果：19 tests，全部 PASS。详见 `test-results.log`。

- 11 个 Python 行为模型测试：固定 5 秒、初始+5、64 种握手/lazy-stream 失败组合、外层再入不额外发送、部分输出不重置、committed 工具不重放、成功重置、空 wrapper 不重置、两种 fallback 策略、全部成员耗尽、每秒取消及 5 秒边界、删除 provider/消息、会话/请求/entry 隔离、手动重试、400/401 立即沿原路 fallback。
- 8 个生产源码静态检查：所有派发入口共享状态、响应成功发生在真实消费后、请求快照与实际模型身份、稳定 UUID 与 committed 清理、取消及 UI defer、限流不落入网络 ladder、严格错误分类、三份 Swift 文件 tree-sitter 语法解析。
- 三份修改文件 tree-sitter 无 ERROR/missing 节点。

上述行为结果来自 Python 状态模型与生产源码断言，不是 Swift 执行测试。tree-sitter 仅验证语法结构，不等同 Swift 编译/类型检查。当前环境无 swiftc、无 Xcode，未宣称编译、签名、设备运行或真实 provider 联调成功。

## 仍需设备验证的边界

1. Xcode 编译和 iOS 真机/mock provider 联调：首次 HTTP 429、HTTP 200 后 SSE 429、Stop 中断倒计时、重试 UI。
2. 固定 5 秒是软件等待时长，后台调度或上游请求耗时可能增加实际墙钟间隔；未使用 Retry-After 或指数退避。
3. 若 provider 已把配额耗尽不可逆地压成无详情 `.rateLimited`，本层无法恢复原始原因，按用户明确要求执行五次限流预算；带 quota 机器码的错误不匹配此规则。
4. 普通网络/5xx 沿用既有重试策略；本次限制的是显式限流预算，不重新定义混合网络故障的总重试上限。
5. 保守成功定义要求完整且有内容的流；收到真实 token 但随后又 429 仍属于当前未完成请求，继续消耗同一五次预算。

`rate-limit-retry.patch` 是此次三个源码文件的审阅补丁；`source-sha256.json` 记录完成时哈希。最终打包由主代理统一执行。
