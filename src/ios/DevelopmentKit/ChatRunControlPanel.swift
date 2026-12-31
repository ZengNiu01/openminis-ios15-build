// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Presented by the status strip's lightning button. All controls use the live
/// execution coordinator; closing this sheet never interrupts a run.
@MainActor struct ChatRunControlPanel: View {
    /// Not observed on purpose: a thinking stream rewrites vm.messages every
    /// ~0.3 s, which re-evaluated every card in this sheet on each tick.
    let vm: AIChatViewModel
    @ObservedObject private var execution = ChatExecutionControl.shared
    @ObservedObject private var jobs = AgentJobRegistry.shared
    @ObservedObject private var health = SessionConnectionHealth.shared
    @ObservedObject private var slots = SessionConcurrencyManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var controlMessage: String?
    @AppStorage("agent.permissionMode") private var permissionModeRaw = ""

    init(vm: AIChatViewModel) { self.vm = vm }

    private var sid: String { vm.executionControlSessionID }
    private var pending: [ChatExecutionControl.PendingStep] { execution.pending(for: sid) }

    /// Frozen when the sheet opens and re-read on demand. A 1 s timeline rebuilt
    /// this whole panel — eight cards inside one ScrollView — every second, which
    /// is what made scrolling drop frames. Durations no longer tick live; the
    /// refresh button re-reads them.
    @State private var panelNow = Date()
    @State private var limitRevision = 0
    @State private var cachedTools: [AssistantBlock] = []
    /// The same defaults key MinisCue reads, so a flip here takes effect on the
    /// very next banner without a restart.
    @AppStorage("minis.shortCues.enabled") private var shortCuesEnabled = true

    var body: some View {
        NavigationView {
            let snapshot = ChatRunStatusMetrics.snapshot(vm: vm,
                connection: vm.sessionId.map { health.status($0) }, now: panelNow)
            let tools = cachedTools
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    overview(snapshot)
                    toolsCard(tools, now: panelNow)
                    agentsCard(tools, now: panelNow)
                    metricsCard(snapshot)
                    executionCard
                    thinkingCard
                    cueCard
                    permissionsCard
                    stopCard
                }
                .padding(18)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(panelBackground.ignoresSafeArea())
            .onAppear { panelNow = Date(); cachedTools = currentTools }
            .onReceive(NotificationCenter.default.publisher(for: ToolCountAutomationMode.settingsChanged)) { note in
                if note.userInfo?["contextLimit"] as? Bool == true, note.object as? String == vm.projectSettingsScope {
                    limitRevision += 1
                }
            }
            .navigationTitle("任务详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { panelNow = Date(); cachedTools = currentTools } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("刷新任务详情")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityLabel("关闭任务详情")
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var panelBackground: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            LinearGradient(colors: [Color.cyan.opacity(0.10), Color.indigo.opacity(0.06), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// The preview API includes history. Scope its fallback exactly as metrics
    /// does, then let the run ledger retain blocks across compaction.
    private var currentTools: [AssistantBlock] {
        let all = vm.messages.filter { $0.role == .assistant }
            .flatMap { $0.blocks.filter { $0.toolStatus != nil } }
        let visible: [AssistantBlock]
        if vm.chatRunMetrics.runID == nil {
            let start = vm.messages.lastIndex { $0.role == .user && !$0.isQueued && !$0.isInternalBridge }
            let ids = Set(vm.messages.dropFirst(start.map { $0 + 1 } ?? vm.messages.count)
                .filter { $0.role == .assistant }.flatMap { $0.blocks }.map(\.id))
            visible = vm.toolPreviewBlocks.filter { ids.contains($0.id) }
        } else {
            visible = vm.toolPreviewBlocks
        }
        let order = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.element.id, $0.offset) })
        return vm.chatRunMetrics.tools(visible: visible, all: all).sorted { lhs, rhs in
            if let left = order[lhs.id], let right = order[rhs.id] { return left < right }
            if let left = lhs.toolStartTime, let right = rhs.toolStartTime, left != right { return left < right }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func overview(_ snapshot: ChatRunStatusSnapshot) -> some View {
        card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bolt.fill").font(.title2).foregroundColor(.yellow)
                    .frame(width: 44, height: 44).background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 7) {
                        Circle().fill(stateColor(snapshot)).frame(width: 8, height: 8)
                        Text(pending.isEmpty ? snapshot.stateTitle : "等待执行确认").font(.title3.bold())
                    }
                    detail("本轮工具已结束 \(snapshot.completedTools) / 已发现 \(snapshot.totalTools)")
                    detail("已结束包括成功、失败和取消；工具比例不代表整个任务的预计完成度。")
                }
                Spacer(minLength: 0)
            }
            if let session = vm.sessionId {
                detail(health.status(session).detail)
                if let position = slots.suspendedSessions.firstIndex(of: session) {
                    Label("当前会话等待运行名额，队列第 \(position + 1) 位", systemImage: "hourglass")
                        .font(.subheadline).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func toolsCard(_ tools: [AssistantBlock], now: Date) -> some View {
        card {
            heading("本轮真实步骤", icon: "list.bullet.rectangle")
            if tools.isEmpty {
                empty("暂无数据", explanation: "本轮尚未发现工具调用。模型思考和输出不伪装成工具步骤。")
            } else {
                ForEach(Array(tools.enumerated()), id: \.element.id) { index, block in
                    if index > 0 { Divider().opacity(0.45) }
                    HStack(alignment: .top, spacing: 12) {
                        Text(String(index + 1)).font(.caption.bold().monospacedDigit())
                            .foregroundColor(.secondary).frame(width: 24, height: 28)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(toolTitle(block)).font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(toolState(block)).foregroundColor(toolColor(block))
                                Text(toolTime(block, now: now)).foregroundColor(.secondary)
                            }.font(.caption).fixedSize(horizontal: false, vertical: true)
                            if let name = snapshotItem(block)?.toolName { detail(name) }
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func childJobs(_ tools: [AssistantBlock]) -> [AgentJob] {
        guard let session = vm.sessionId else { return [] }
        let ids = Set(tools.compactMap(\.toolUseId))
        return jobs.list().filter { job in
            guard job.target.parentSessionId == session else { return false }
            if job.state == .running || job.state == .pending { return true }
            if case .childOfCurrent(_, let toolID) = job.target, let toolID { return ids.contains(toolID) }
            return false
        }.sorted { $0.createdAt < $1.createdAt }
    }

    private var queuedChildren: [AgentJobRegistry.QueuedDelegation] {
        guard let session = vm.sessionId else { return [] }
        return jobs.queuedDelegations.filter { $0.parentSessionId == session }
    }

    private func agentsCard(_ tools: [AssistantBlock], now: Date) -> some View {
        let children = childJobs(tools)
        let queue = queuedChildren
        let running = children.filter { $0.state == .running }.count
        return card {
            heading("并发子代理", icon: "person.2.wave.2")
            detail("运行 \(running) · 排队 \(queue.count) · 本会话并发上限 \(AgentJobRegistry.maxChildJobsPerParent)")
            if children.isEmpty && queue.isEmpty {
                empty("暂无数据", explanation: "当前会话没有运行中、排队中或本轮已登记的子代理。")
            }
            ForEach(children) { job in
                Divider().opacity(0.45)
                VStack(alignment: .leading, spacing: 6) {
                    Text(job.title.isEmpty ? "子代理任务" : job.title).font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    detail([job.subAgentName, jobState(job), job.elapsed.map(duration)].compactMap { $0 }.joined(separator: " · "))
                    if let summary = job.summaryLine, !summary.isEmpty { detail(summary) }
                }.accessibilityElement(children: .combine)
            }
            ForEach(queue, id: \.toolUseId) { item in
                Divider().opacity(0.45)
                VStack(alignment: .leading, spacing: 6) {
                    Text((item.args["tool_title"] as? String) ?? "等待子代理运行名额")
                        .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    detail("排队中 · 已等待 \(duration(now.timeIntervalSince(item.queuedAt)))")
                }.accessibilityElement(children: .combine)
            }
            detail("排队来自真实调度队列；已结束任务仅保留能与本轮工具对应的记录。")
        }
    }

    private func metricsCard(_ snapshot: ChatRunStatusSnapshot) -> some View {
        card {
            heading("上下文与输出", icon: "chart.bar.xaxis")
            metric("上下文占用", value: percent(snapshot.contextFraction), fraction: snapshot.contextFraction, color: .green)
            if let usage = vm.contextUsage { detail("\(usage.usedTokens) / \(usage.windowTokens) Token") }
            metric("本轮工具结束比例", value: percent(snapshot.toolFraction), fraction: snapshot.toolFraction, color: .cyan)
            Divider().opacity(0.45)
            valueRow("本轮输出 Token", snapshot.outputTokens.map { (snapshot.speedEstimated ? "≈" : "") + String($0) } ?? "暂无数据")
            valueRow("模型输出速度", snapshot.tokensPerSecond.map {
                String(format: snapshot.speedEstimated ? "≈%.1f Token/秒" : "%.1f Token/秒", $0)
            } ?? "暂无数据")
            detail(snapshot.speedEstimated ? "≈ 表示输出 Token 与速度使用估算口径；速度按本轮模型流式输出时长计算。" : "速度按本轮已记录的输出 Token 与模型流式输出时长计算。")
            valueRow("已验证代码变更", changeText(snapshot))
            detail("缺少可靠 Token、上下文分母、计时或代码差异时显示“暂无数据”。")
            Divider().opacity(0.45)
            contextProgressLimitEntry
        }
    }

    // MARK: - Context progress limit

    private var nativeContextLimit: Int { vm.resolveCurrentEntry()?.model.contextWindowTokens ?? 0 }

    /// The single row that replaces the inline preset grid: its title carries
    /// the limit that is actually in effect, so the number is readable without
    /// opening anything, and the full controls live one tap deeper.
    private var contextProgressLimitEntry: some View {
        _ = limitRevision
        let effective = ChatSurfacePreferences.effectiveContextProgressLimit(native: nativeContextLimit, scope: vm.projectSettingsScope)
        // iOS 15 target: the trailing-closure NavigationLink(destination:) form is
        // iOS 16+; keep the explicit destination initialiser.
        return NavigationLink(destination: ContextLimitSettingsView(vm: vm)) {
            HStack(spacing: 12) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text("上下文上限").font(.subheadline.weight(.semibold))
                    Text(effective.isUserCap
                         ? "自定义上限，达到前自动压缩"
                         : "跟随模型原生上限")
                        .font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Text(Self.limitText(effective.limit > 0 ? effective.limit : 0))
                    .font(.headline.weight(.bold)).monospacedDigit()
                    // Yellow marks the value that is actually in force: a plain
                    // secondary label made a saved cap look like placeholder text.
                    .foregroundColor(effective.isUserCap ? Color.yellow : Color.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(
                        (effective.isUserCap ? Color.yellow : Color.primary).opacity(0.16),
                        in: Capsule())
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold)).foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("上下文上限")
        .accessibilityValue(effective.isUserCap
            ? "已设为 " + Self.limitText(effective.limit)
            : "跟随模型原生上限 " + Self.limitText(nativeContextLimit))
    }

    /// "15 万" / "150k" / "15 万tok" — the same formatter the progress bar uses,
    /// so the number on the row and the number in the bar always match.
    static func limitText(_ tokens: Int) -> String {
        tokens <= 0 ? "跟随模型" : ChatSurfacePreferences.formatTokens(tokens)
    }

    /// Accepts plain tokens ("150000"), a 万 suffix ("15万", "12.5万") and an
    /// m suffix ("1.5m"). Decimals are allowed.
    static func parseLimit(_ raw: String) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        var multiplier = 1.0
        var number = text
        if number.hasSuffix("万") {
            multiplier = 10_000
            number.removeLast()
        } else if number.hasSuffix("w") {
            multiplier = 10_000
            number.removeLast()
        } else if number.hasSuffix("m") {
            multiplier = 1_000_000
            number.removeLast()
        }
        guard let value = Double(number.replacingOccurrences(of: ",", with: "")) else { return nil }
        return Int((value * multiplier).rounded())
    }

    private var executionCard: some View {
        card {
            heading("执行模式", icon: "play.circle")
            detail("决定下一步工具何时执行。选择实时写入当前会话的执行控制。")
            ForEach(ChatExecutionMode.allCases, id: \.rawValue) { mode in
                selection(title: modeTitle(mode), symbol: modeSymbol(mode),
                          description: modeDescription(mode), selected: execution.mode(for: sid) == mode) {
                    execution.setMode(mode, for: sid)
                    controlMessage = nil
                }
            }
            if !pending.isEmpty {
                Divider().opacity(0.45)
                Text("待执行 \(pending.count) 步").font(.subheadline.bold())
                ForEach(Array(pending.enumerated()), id: \.element.id) { index, step in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(index + 1). \(step.title)").font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        detail(step.toolName)
                    }
                }
                if execution.mode(for: sid) == .step {
                    Button { execution.approveOnce(for: sid) } label: {
                        Label("执行一步", systemImage: "play.fill").font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 17))
                    }.buttonStyle(.plain).foregroundColor(.accentColor)
                        .disabled(!execution.canApproveOnce(for: sid))
                        .opacity(execution.canApproveOnce(for: sid) ? 1 : 0.45)
                    if !execution.canApproveOnce(for: sid) { detail("上一项仍在执行，完成后才能放行下一步。") }
                    detail("每次只放行队列第一项，不预先授权下一步；工具权限仍按原生权限设置判断。")
                } else if execution.mode(for: sid) == .plan {
                    detail("规划模式阻止工具执行。需要实际操作时，请切换自动执行或逐步确认。")
                }
            }
            detail("模式切换只影响后续执行边界。已经提交的 Irisin 事务不会因切换模式而取消、回滚或重放。")
        }
    }

    private var thinkingCard: some View {
        let unsupported = execution.capabilities(for: vm)
        return card {
            heading("思考控制", icon: "brain.head.profile")
            detail("选择沿用你的思考设置，或由系统按任务阶段选择。它与执行方式分别控制。")
            valueRow("用户设置的思考档位", vm.currentThinkingLevel.displayName)
            detail(execution.selectionDescription(for: vm))
            ForEach(ChatThinkingStyle.allCases, id: \.rawValue) { style in
                selection(title: style == .userDefault ? "默认 · 跟随用户设置" : "自动 · 按任务调节",
                          symbol: style == .userDefault ? "slider.horizontal.3" : "sparkles",
                          description: thinkingDescription(style),
                          selected: execution.style(for: sid) == style,
                          unavailable: unsupported[style]) {
                    controlMessage = execution.setStyle(style, vm: vm)
                }
            }
            if let controlMessage { detail(controlMessage).foregroundColor(.orange) }
            detail("仅在当前模型支持的等级中选择，不覆盖保存的思考设置，不切换模型或权限。当前已发出的请求保持原快照，后续请求生效。")
        }
    }

    /// Cue switches, one row per banner family, plus a master switch. Each row
    /// writes its own defaults key that MinisCue reads, so muting the build cue
    /// leaves the respring warning audible.
    private var cueCard: some View {
        card {
            heading("提示音效", icon: "speaker.wave.2")
            Toggle("总开关", isOn: $shortCuesEnabled)
            ForEach(MinisCue.Kind.allCases, id: \.self) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { MinisCue.kindEnabled(kind) },
                    set: { MinisCue.setKindEnabled($0, for: kind) }))
                    .disabled(!shortCuesEnabled)
            }
            detail("每一类状态独立保存：关掉“构建”不影响“重启桌面”或“执行异常”。总开关关闭时全部静音。原生命令开始的弹窗本来就不发声。")
        }
    }

    private var permissionsCard: some View {
        // AppStorage makes changes in the pushed native page immediately visible.
        let _ = permissionModeRaw
        return card {
            heading("原生权限", icon: "hand.raised")
            valueRow("当前权限", nativePermissionTitle)
            NavigationLink(destination: DevelopmentNativeSettingsPermissionsView()) {
                HStack(spacing: 12) {
                    Image(systemName: "slider.horizontal.3")
                    Text("管理原生权限").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .padding(16).frame(minHeight: 50)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 17))
            }.buttonStyle(.plain).foregroundColor(.accentColor)
            detail("执行模式与原生权限分开保存。Full（完全）不等于自动执行，逐步确认也不会把 Full 改成严格权限。")
            detail("自动 + Full：工具按任务连续执行，不额外加入逐步确认弹窗；原生服务验证和“使用屏幕前询问”等既有规则仍按设置生效。")
            detail("逐步 + Full：每次只需在这里点“执行一步”放行一项；不会额外要求把权限降为严格或重复确认 Full。")
            detail("规划 + Full：阻止后续工具执行，只进行分析和规划；Full 偏好保持原值。默认 / 自动思考只控制思考档位来源，不改变任何权限。")
        }
    }

    private var nativePermissionTitle: String {
        switch DevelopmentNativePermissions.current.mode {
        case .confirm: return "严格 · Confirm"
        case .relaxed: return "宽松 · Relaxed"
        case .full: return "完全 · Full"
        }
    }

    private var stopCard: some View {
        let hasChildren = vm.sessionId.map { !jobs.activeChildren(parent: $0).isEmpty || jobs.queuedCount(parent: $0) > 0 } ?? false
        let canStop = vm.isProcessing || hasChildren || !pending.isEmpty
        return card {
            heading("运行控制", icon: "stop.circle")
            Button(role: .destructive) {
                execution.cancelPending(for: sid)
                vm.cancel()
            } label: {
                Label("停止当前任务", systemImage: "stop.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 17))
            }
            .buttonStyle(.plain).foregroundColor(.red).disabled(!canStop).opacity(canStop ? 1 : 0.45)
            detail("停止当前会话工作、待执行步骤、子代理和排队任务。已经提交的 Irisin 事务不取消、不重放；关闭面板不会停止任务。")
        }
    }

    // All descriptions are unrestricted multiline text, including Dynamic Type.
    private func modeTitle(_ mode: ChatExecutionMode) -> String {
        switch mode {
        case .auto: return "自动执行 · Auto"
        case .step: return "逐步确认 · Step"
        case .plan: return "仅做规划 · Plan"
        }
    }
    private func modeSymbol(_ mode: ChatExecutionMode) -> String {
        switch mode {
        case .auto: return "play.circle.fill"
        case .step: return "hand.tap.fill"
        case .plan: return "list.bullet.clipboard"
        }
    }
    private func modeDescription(_ mode: ChatExecutionMode) -> String {
        switch mode {
        case .auto:
            return "模型按任务连续调用工具并推进工作，无需逐步点执行。\n原生权限规则继续生效；遇到权限、问题或其他必要确认时，仍需按对应提示处理。"
        case .step:
            return "每次工具执行前在这里等待，由你点“执行一步”放行队列第一项。\n一次只放行一项，不为后续工具保存预授权；Full 权限下仍使用此执行按钮，不额外重复确认 Full。"
        case .plan:
            return "允许模型分析需求、解释方案和给出计划，阻止后续工具实际执行。\n不读取文件、不运行命令、不提交修改等工具操作；需要执行时切换自动或逐步。原生 Full 权限不改变，已提交事务不撤销重放。"
        }
    }
    private func thinkingDescription(_ style: ChatThinkingStyle) -> String {
        switch style {
        case .userDefault:
            return "每次请求沿用你在会话思考等级选择器中设置的档位。\n保留你当前和后续修改的思考设置，不由面板替你改成低或高；不切换模型，不改变权限。"
        case .automatic:
            return "每次对话模型请求根据任务复杂度、工具错误和推进阶段，在当前模型支持的等级内选择合适的思考强度。\n自动选择不覆盖你保存的思考档位；压缩等辅助请求仍沿用原设置。后续请求生效，不切换模型、不放宽权限，也不自动放行工具。"
        }
    }

    private func selection(title: String, symbol: String, description: String, selected: Bool,
                           unavailable: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.title3).frame(width: 24).padding(.top, 1)
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.headline)
                    Text(description).font(.subheadline).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let unavailable {
                        Text(unavailable).font(.caption).foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundColor(selected ? .accentColor : .secondary)
                    .accessibilityHidden(true)
            }
            .foregroundColor(.primary).padding(16)
            .background(RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous)
                .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.07), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        }
        .buttonStyle(.plain).disabled(unavailable != nil)
        .accessibilityLabel(title + "。" + description + (unavailable.map { "。" + $0 } ?? ""))
        .accessibilityValue(selected ? "已选中" : "未选中")
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ChatRunPanelGlass())
    }
    private func heading(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon).font(.headline).foregroundColor(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private func detail(_ text: String) -> some View {
        Text(text).font(.caption).foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private func empty(_ title: String, explanation: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundColor(.secondary)
            detail(explanation)
        }.padding(.vertical, 6)
    }
    private func valueRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
    private func metric(_ title: String, value: String, fraction: Double?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            valueRow(title, value)
            if let fraction {
                ProgressView(value: min(1, max(0, fraction))).tint(color)
                    .accessibilityLabel(title).accessibilityValue(value)
            }
        }
    }
    private func percent(_ fraction: Double?) -> String {
        fraction.map { String(format: "%.1f%%", min(1, max(0, $0)) * 100) } ?? "暂无数据"
    }
    private func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "暂无耗时数据" }
        if seconds < 60 { return String(format: "%.1f 秒", seconds) }
        if seconds < 3600 { return "\(Int(seconds) / 60) 分 \(Int(seconds) % 60) 秒" }
        return "\(Int(seconds) / 3600) 小时 \((Int(seconds) % 3600) / 60) 分"
    }
    private func snapshotItem(_ block: AssistantBlock) -> ToolSnapshotItem? {
        guard let id = block.toolUseId else { return nil }
        return vm.toolSnapshots.first { $0.id == id }
    }
    private func toolTitle(_ block: AssistantBlock) -> String {
        if let summary = block.toolSummary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return summary }
        if !block.toolDescription.isEmpty { return block.toolDescription }
        return snapshotItem(block)?.toolName ?? "工具步骤"
    }
    private func toolTime(_ block: AssistantBlock, now: Date) -> String {
        if let id = block.toolUseId, pending.contains(where: { $0.toolID == id }) { return "尚未执行" }
        if let id = block.toolUseId, jobs.isQueued(toolUseId: id) { return "等待运行名额" }
        if block.toolStatus == .running, let start = block.toolStartTime {
            return "已执行 " + duration(max(0, now.timeIntervalSince(start)))
        }
        if let elapsed = block.toolDuration ?? snapshotItem(block)?.snapshot.duration {
            return "耗时 " + duration(elapsed)
        }
        return "暂无耗时数据"
    }
    private func toolState(_ block: AssistantBlock) -> String {
        if let id = block.toolUseId, jobs.isQueued(toolUseId: id) { return "子代理排队中" }
        if let id = block.toolUseId, pending.contains(where: { $0.toolID == id }) { return "等待执行确认" }
        switch block.toolStatus {
        case .streaming?: return "正在接收工具参数"
        case .running?: return "正在执行"
        case .success?: return "成功"
        case .failed?: return "失败"
        case .cancelled?: return "已取消"
        case nil: return "暂无状态数据"
        }
    }
    private func toolColor(_ block: AssistantBlock) -> Color {
        switch block.toolStatus {
        case .success?: return .green
        case .failed?: return .red
        case .running?, .streaming?: return .orange
        default: return .secondary
        }
    }
    private func jobState(_ job: AgentJob) -> String {
        switch job.state {
        case .pending: return "等待启动"
        case .running: return "正在运行"
        case .done: return "已完成"
        case .cancelled: return "已取消"
        case .failed: return "失败"
        case .timeout: return "已超时"
        }
    }
    private func stateColor(_ snapshot: ChatRunStatusSnapshot) -> Color {
        switch snapshot.stateKind {
        case .working: return .green
        case .waitingForConfirmation: return .orange
        case .reconnecting: return .orange
        case .failed: return .red
        case .idle: return .secondary
        case .building: return .blue
        case .installing: return .purple
        case .preparing: return .orange
        case .nativeRunning: return .teal
        case .respringing: return .red
        case .compacting: return .cyan
        case .transferring: return .indigo
        case .childrenRunning: return .indigo
        case .built, .installed: return .green
        }
    }
    private func changeText(_ snapshot: ChatRunStatusSnapshot) -> String {
        guard let added = snapshot.addedLines, let removed = snapshot.removedLines else { return "暂无数据" }
        return "+\(added) / −\(removed) 行"
    }
}

/// Real iOS 26 API, with an iOS 15 material fallback. No fictional iOS 27 API.
private struct ChatRunPanelGlass: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.035), radius: 12, y: 5)
        }
    }
}

// MARK: - Context limit settings

/// Pushed from the lightning panel's single "上下文上限" row.
///
/// Every write also calls `publishContextUsage()`. `contextUsage` caches the
/// denominator and nothing else recomputed it until the next turn, so a stored
/// change left the bar measuring against the old window — the reason repeated
/// edits looked like they did nothing. Re-publishing in the same step keeps the
/// bar, the panel figure and the compaction policy on the same number.
///
/// A value at or above the model's native window is stored but cannot bind, so
/// the page says so instead of reporting a cap that is not in effect.
@MainActor struct ContextLimitSettingsView: View {
    @ObservedObject var vm: AIChatViewModel
    @State private var text = ""
    @State private var message: String?
    /// Bumped after each write: `UserDefaults` is not observed here, so this is
    /// what makes the rows re-read the value they just changed.
    @State private var revision = 0

    private var nativeLimit: Int { vm.resolveCurrentEntry()?.model.contextWindowTokens ?? 0 }
    private var storedValue: Int { _ = revision; return ChatSurfacePreferences.contextProgressLimit(scope: vm.projectSettingsScope) }
    private var effective: (limit: Int, isUserCap: Bool) {
        _ = revision
        return ChatSurfacePreferences.effectiveContextProgressLimit(native: nativeLimit, scope: vm.projectSettingsScope)
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Text("当前生效上限").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(ChatRunControlPanel.limitText(effective.limit))
                        .font(.headline.weight(.bold)).monospacedDigit()
                        .foregroundColor(effective.isUserCap ? Color.yellow : Color.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(
                            (effective.isUserCap ? Color.yellow : Color.primary).opacity(0.16),
                            in: Capsule())
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(effective.isUserCap
                    ? "已设为 " + ChatRunControlPanel.limitText(effective.limit)
                    : "跟随模型原生上限 " + ChatRunControlPanel.limitText(nativeLimit))
                // Only a value above the native window needs a note. An equal
                // value binds the same number, and saying it "does not take
                // effect" there was a false warning about the user's own input.
                if nativeLimit > 0 && storedValue > nativeLimit {
                    Text("已保存 \(ChatRunControlPanel.limitText(storedValue))，高于该模型原生上限 \(ChatRunControlPanel.limitText(nativeLimit))；压缩会按模型上限提前触发。")
                        .font(.caption).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !effective.isUserCap {
                    Text("未设自定义上限，进度条与压缩按模型原生窗口计算。")
                        .font(.caption).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text(vm.projectSettingsScope == "unassigned" ? "未归属项目的会话共享上限" : "同项目会话共享上限")
            }

            Section {
                HStack(spacing: 8) {
                    presetChip("默认", selected: storedValue == 0) { reset() }
                    ForEach(ChatSurfacePreferences.contextProgressPresets, id: \.self) { preset in
                        presetChip(ChatRunControlPanel.limitText(preset), selected: storedValue == preset) {
                            apply(preset)
                        }
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("快捷预设")
            }

            Section {
                TextField("如 120000、12.5万、1.5m", text: $text)
                    .keyboardType(.decimalPad)
                Button("应用自定义上限") {
                    guard let value = ChatRunControlPanel.parseLimit(text) else {
                        message = "请输入有效数字，例如 150000 或 12.5万。"
                        return
                    }
                    apply(value)
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("自定义")
            }

            Section {
                ForEach(ChatSurfacePreferences.TokenDisplayStyle.allCases, id: \.self) { style in
                    Button { selectStyle(style) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(style.title).font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                Text(style.detail).font(.caption).foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 3) {
                                if currentStyle == style {
                                    Image(systemName: "checkmark").font(.caption.weight(.bold))
                                        .foregroundColor(.yellow)
                                }
                                Text(ChatSurfacePreferences.formatTokens(150_000, style: style))
                                    .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(currentStyle == style ? "当前已选中" : "未选中")
                }
            } header: {
                Text("数字显示样式")
            } footer: {
                Text("只影响上下文上限进度条和本页显示的 Token 数字，状态条保持原样。")
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Button {
                    reset()
                } label: {
                    Label("恢复模型默认", systemImage: "arrow.counterclockwise")
                }
                if let message {
                    Text(message).font(.caption).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                Text("最低 5 万 Token。可以高于当前模型原生上限，压缩仍按模型上限触发，因此可能提前开始。达到上限前会自动压缩整理，压缩期间可以继续输入，压缩完成后自动继续当前会话。")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .navigationTitle("上下文上限")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func apply(_ tokens: Int) {
        let floor = ChatSurfacePreferences.contextProgressMinimum
        // A value above the model's own window is kept as entered. The model
        // cannot use more than its native window, so compression still happens
        // at that ceiling — but silently rewriting the user's number to "default"
        // made the setting look broken. Say what will happen instead.
        let clamped = max(tokens, floor)
        ChatSurfacePreferences.setContextProgressLimit(clamped, scope: vm.projectSettingsScope)
        revision += 1
        if vm.contextUsage == nil { vm.publishContextUsage() }
        text = ""
        if nativeLimit > 0 && clamped > nativeLimit {
            message = "已保存 \(ChatRunControlPanel.limitText(clamped))，高于该模型原生上限 \(ChatRunControlPanel.limitText(nativeLimit))；压缩会按模型上限提前触发。"
        } else {
            message = clamped != tokens
                ? "已按范围调整：最低 5 万，实际设为 \(ChatRunControlPanel.limitText(clamped))，进度条已按新上限重算。"
                : "已设为 \(ChatRunControlPanel.limitText(clamped))，进度条已按新上限重算。"
        }
    }

    private var currentStyle: ChatSurfacePreferences.TokenDisplayStyle {
        _ = revision
        return ChatSurfacePreferences.tokenDisplayStyle
    }

    private func selectStyle(_ style: ChatSurfacePreferences.TokenDisplayStyle) {
        ChatSurfacePreferences.setTokenDisplayStyle(style)
        revision += 1
    }

    private func reset() {
        ChatSurfacePreferences.setContextProgressLimit(nil, scope: vm.projectSettingsScope)
        revision += 1
        if vm.contextUsage == nil { vm.publishContextUsage() }
        text = ""
        message = "已恢复跟随模型原生上限。"
    }

    private func presetChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(selected ? Color.yellow.opacity(0.22) : Color.primary.opacity(0.06),
                            in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(selected ? "当前已选中" : "未选中")
    }
}
