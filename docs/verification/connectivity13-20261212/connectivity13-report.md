# 1.15.13 网络连接等待修复报告（最终口径）

最终实现以用户最新要求为准：取消网络检测新增的主动超时取消、自动暂停和周期重发；默认等待 60 秒只改变提示。正常连接/接收显示“正在思考…”，持续等待满阈值才显示“正在重新连接”。不再执行 10+2 或 60+5 调度。

## 明确根因证据

修复前 `AIChatViewModel+Fallback.swift` 的 `streamWithRateLimitRetry` 把真实 `provider.streamAgentMessage` 与 `Task.sleep(10_000_000_000)` 放入 throwing task group 竞速，未 verified 时 10 秒抛 `ChatConnectionLost` 并 cancelAll，能直接取消仍在建立连接或 prefill 的请求。verified 后该分支还会额外按 `responseIdleTimeout` 抛错。

修复前 `AIChatViewModel+SSEStream.swift` 同时存在 `let effectiveTimeout = !opened ? 10.0 : stallTimeoutSeconds`，且 `routeUnavailableSince >= 10`、当前等待 >=10 秒即 `stallWatchdog.fire(ChatConnectionLost(...))`。这使 NWPath/VPN/Wi-Fi 抖动也能主动打断已经连接的长思考流。

修复前 `SessionConnectionHealth.swift` 的 NWPath 回调立即写 `modelConnected = false`、覆盖模型图标与“正在重新连接”；`recover` 按10秒等待、暂停2秒持续循环，造成短暂思考被误判并反复自动暂停。

## 最终生产变更

- `src/ios/Agent/Chat/AIChatViewModel+Fallback.swift`：删除首响应 throwing task-group deadline 竞速，直接在 TaskLocal probe 作用域 await provider；真实用户 Stop 仍由原任务取消传递给 provider。
- `src/ios/Agent/Chat/AIChatViewModel+SSEStream.swift`：删除会 fire/throw 的 StreamStallWatchdog 和逐事件 throwing-group 竞速；直接 await stream iterator。保留每秒一次的纯观察任务，只读取等待起点并通知 health 更新提示，不能取消或抛错进入 provider 流。未拿 headers/首事件与 verified 后长思考均不受 health 新增计时器中断。
- `src/ios/DevelopmentKit/SessionConnectionHealth.swift`：NWPath 只记录路径变化，连续30秒不可用后可发横幅，不改工具/native lane或取消模型流；begin/received 文案统一“正在思考…”。`waiting` 仅在 `max(60, snapshot.waitSeconds)` 后写“正在重新连接”，不改 connected/recovery，不暂停、不重发。恢复真实输出后返回思考文案。
- `recover` 删除全部人工等待、pauseSeconds 和循环重发。真实 transport error 只发布连接断开横幅并抛出错误退出恢复分支；主线程在 AgentLoop 接住该错误后保留原始 provider error。已提交任务与已完成工具结果保留，不能重放 mutation。
- `ModelConnectionProbe` 保留 TaskLocal headers 验证，新增不可变 `startedAt` 与 `timing` 快照供提示观察。消费主线程的 `ConnectionRetryTiming.snapshot` API；没有修改 parser/Send/InteractionTiming、版本、包或指标状态 UI。
- 新请求、真实响应、流结束、用户停止会取消旧观察任务；所有 model health 更新绑定 requestToken，用户停止使旧 token 失效。真实失败可立即记入 modelConnected 事实，但连接图标/失败文案按至少60秒反馈阈值保护，工具 lane 不被覆盖。

## Timing 最终解释

`waitSeconds` 是提示阈值，默认60秒；`pauseSeconds` 不再参与网络生产调度。无论旧存储或外部构造的 waitForever 值如何，这三个网络生产文件均没有因该配置执行主动 deadline/暂停。主线程最终 snapshot 固定 waitForever=true、pauseSeconds=0，并处理旧暂停指令为“功能已移除”。

已取消该消费层原有120秒 idle watchdog 的主动 fire；provider 的 responseIdleTimeout 设置与底层 URLSession 配置未被重写，OpenAI per-provider 较长 request timeout 仍保留。Anthropic/OpenAI/Gemini 多条底层 session 的 request timeout 为600秒，服务端、URLSession、实际网络仍可能返回真实错误，因此不能宣传“永久连接”。本修复保证新增网络检测不会因10秒、60秒或120秒 health计时主动截断。

## 验证

2026-12-12 本地执行：

```text
python3 tools/test-connectivity13.py
Ran 9 tests — OK
python3 tools/test-round11-connection-consent.py
Ran 33 tests — OK
```

共42项通过。专项覆盖首响应无deadline竞速、verified长思考无health取消、60秒仅文案、真实失败无sleep/pause/replay、NWPath观察性、token与Stop取消旧任务、native mutation guard保留，并对3个生产修改文件执行tree-sitter Swift语法解析。历史专项已将过时10+2/60+5断言更新为最终无自动暂停语义，并兼容并行显示包装类型。

日志：`/var/minis/workspace/connectivity13-check.log`。

验证范围是源码契约、既有虚拟时钟/授权测试和Swift语法树；本环境无Apple SDK/Xcode与Swift编译器，未声称iOS编译、安装或真机弱网/后台运行通过。建议主线程最终打包前执行完整Swift类型检查，真机验证长prefill/长思考、VPN/Wi-Fi抖动、Stop、真实网络断开及已提交工具不重放。
