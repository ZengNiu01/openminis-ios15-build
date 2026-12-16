# 本次源码改动清单

- src/ios/DevelopmentKit/DevelopmentAgentSessions.swift（新增）：真实原生agent会话、caller绑定handle、事件分页/重放处理、单次中文审批、所有者验证接入、未知结果防重复提交。
- src/ios/DevelopmentKit/DevelopmentRootOwnerCheck.swift（新增）：LocalAuthentication，与上游DeviceOwnerCheck规则一致，生物识别复用为0。
- DevelopmentRuntime.swift：真实会话操作在现有permit与namespace检查内分发。
- DevelopmentOperations.swift：新会话schema及Irisin发现信息；不开放App直发agentRunCode/任意agentApprove。
- AIChatViewModel+ToolDefinitions.swift、+ConcurrentTools.swift、+SystemPrompt.swift：可发现apelin_native原生工具、可信session上下文、说明普通开发免确认与root逐次检查。
- MinisLegacyNavigation.swift：iOS16+原生NavigationStack/NavigationPath+typed destination，静态sheet不走custom router；iOS15兼容路径保留。
- test_root_authorization.py（新增25项）、test_navigation_runtime.py（新增9项）、test_ios15_adapters.py（保持18项并更新导航契约）、check-development-integration.py、check-development-syntax.py：标准回归与新源码语法覆盖。
- 用户第三轮6文件：deps/build_ffmpeg.sh、AgentWidgetBundle.swift、ContentView.swift、Support/MacOS27GlassWorkaround.swift、主/overlay ToolRunner.swift；逐字节原基线匹配后应用用户patch，修复后哈希匹配fixed。
- deps/agent-port59/agent-kwwk/port.json：只同步本次变化的ToolRunner overlay SHA；历史inventories不伪造重置，遗留失败明确记录。
- .github/workflows/cloud-build.yml、scripts/cloud-validate.py：保留现代CI依赖环境，增加可选Intel runner，默认仍macos-26；未触发CI。
- tools/test-round3-integration.py（新增8项）：输入/6文件一致性、host/device编译隔离、widget/初始导航/泛型/JSON限定、overlay SHA与CI保留。
- ROOT-INTEGRATION-20261209.zh-CN.md、docs/verification/root-integration-20261209/：研究、固定Irisin源码与provenance、第三轮历史证据及合并报告、测试日志和真实限制。

最终全包 SOURCE-CHANGES.json 对上一个完整包按每文件SHA256/kind/mode比较，列出本次全部新增/变更和任何缺失路径；以该清单为完整机器可核对结果。
