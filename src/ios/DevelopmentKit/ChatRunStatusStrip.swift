import SwiftUI

/// A live status surface. The source artwork supplies leather/stitching only;
/// every label, dot and arc below comes from the issuing conversation.
@MainActor struct ChatRunStatusStrip: View {
    @ObservedObject var vm: AIChatViewModel
    @ObservedObject private var health = SessionConnectionHealth.shared
    @Environment(\.sizeCategory) private var sizeCategory
    @State private var showDetails = false
    @State private var showControlPanel = false
    @State private var availableWidth: CGFloat = 390
    @AppStorage(ChatSurfacePreferences.statusStripStyleKey) private var backgroundStyle = ChatSurfacePreferences.StatusStripStyle.leather.rawValue
    @AppStorage(ChatSurfacePreferences.outputTokensVisibleKey) private var outputTokensVisible = true
    @AppStorage(ChatSurfacePreferences.outputSpeedVisibleKey) private var outputSpeedVisible = true
    @AppStorage(ChatSurfacePreferences.outputMetricPlacementKey) private var outputMetricPlacement = ChatSurfacePreferences.OutputMetricPlacement.tokensInBadge.rawValue
    @State private var outputMetricNotice: String?

    /// How many rings the single row would have to carry. The optional ones
    /// appear only while that work is live, so a width-only rule cannot tell
    /// a two-ring row from a five-ring one.
    private var visibleRingCount: Int {
        2 + (liveConcurrencyRing != nil ? 1 : 0)
          + (liveFileTransferRing != nil ? 1 : 0)
          + (liveBuildRing != nil ? 1 : 0)
    }

    private func usesTwoRows(_ snapshot: ChatRunStatusSnapshot) -> Bool {
        let digits = String(snapshot.completedTools).count + String(snapshot.totalTools).count
        let changeDigits = String(snapshot.addedLines ?? 0).count + String(snapshot.removedLines ?? 0).count
        // The width floor was 355, which put a 375 pt phone (iPhone 13 mini,
        // SE 3rd gen) into two rows even though its content fits on one line:
        // the row it gained held only the rings and the speed. 336 keeps a
        // genuinely narrow strip in two rows while letting these widths stay
        // single-row; a ring-heavy row still splits, because each ring is 17 pt.
        return tall || availableWidth < 336 || digits > 6 || changeDigits > 6
            || (digits + changeDigits > 8 && availableWidth < 430)
            || (visibleRingCount > 3 && availableWidth < 380)
    }

    private var state: ChatRunStatusSnapshot {
        ChatRunStatusMetrics.snapshot(vm: vm, connection: vm.sessionId.map { health.status($0) })
    }
    private var tall: Bool { sizeCategory.isAccessibilityCategory }

    /// The two values live in fixed places. "Swap" only exchanges what each
    /// place shows; neither value is ever duplicated into the other place.
    private var placement: ChatSurfacePreferences.OutputMetricPlacement {
        ChatSurfacePreferences.OutputMetricPlacement(rawValue: outputMetricPlacement) ?? .tokensInBadge
    }
    private var stripMetricVisible: Bool {
        placement == .tokensInBadge ? outputSpeedVisible : outputTokensVisible
    }
    private var badgeMetricVisible: Bool {
        placement == .tokensInBadge ? outputTokensVisible : outputSpeedVisible
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let snapshot = state
            GeometryReader { geometry in
                let small = geometry.size.width < 430
                let size: CGFloat = small ? 10 : 11
                Group {
                    if usesTwoRows(snapshot) {
                        VStack(spacing: 10) {
                            HStack(spacing: 10) { lightning; counter(snapshot); status(snapshot); Spacer(minLength: 0) }
                            HStack(spacing: 10) { rings(snapshot); changes(snapshot); Spacer(minLength: 0); stripMetric(snapshot) }
                        }
                        .font(.system(size: tall ? 14 : 11, weight: .medium, design: .monospaced))
                    } else {
                        HStack(spacing: small ? 5 : 8) {
                            lightning
                            separator
                            counter(snapshot)
                            separator
                            status(snapshot)
                            Spacer(minLength: 2)
                            rings(snapshot)
                            // Only shown when there is a real before/after
                            // measurement; an em dash row was pure noise.
                            if hasChanges(snapshot) {
                                separator
                                changes(snapshot)
                            }
                            if stripMetricVisible {
                                separator
                                stripMetric(snapshot)
                            }
                        }
                        .font(.system(size: size, weight: .medium, design: .monospaced))
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, small ? 13 : 17)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .onAppear { availableWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { availableWidth = $0 }
            }
            // Two rows of 11 pt monospace plus the 10 pt gap need ~50 pt; 92 left
            // a tall empty band under the leather art. 64 still clears the
            // capsule's 17 pt cap insets.
            .frame(height: usesTwoRows(snapshot) ? 64 : 44)
            .background {
                ZStack {
                    if backgroundStyle == ChatSurfacePreferences.StatusStripStyle.leather.rawValue {
                        Image("LeatherRunStatus")
                            .resizable(capInsets: EdgeInsets(top: 17, leading: 26, bottom: 17, trailing: 26), resizingMode: .stretch)
                            .accessibilityHidden(true)
                        Capsule().fill(Color.black.opacity(0.16)).padding(3)
                    } else {
                        Capsule().fill(ChatColors.background.opacity(ChatSurfacePreferences.wallpaperSurfaceOpacity))
                        Capsule().strokeBorder(Color.primary.opacity(0.13), lineWidth: 0.8)
                    }
                }
            }
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
            .sheet(isPresented: $showDetails) { details }
            .sheet(isPresented: $showControlPanel) { ChatRunControlPanel(vm: vm) }
        }
    }

    // The user-defined lightning action opens live task and execution controls.
    private var lightning: some View {
        Button { showControlPanel = true } label: {
            Image(systemName: "bolt.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.yellow)
                .frame(width: 28, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开任务运行与执行设置")
    }
    private var separator: some View {
        Rectangle().fill(Color.white.opacity(0.22)).frame(width: 1, height: 18).accessibilityHidden(true)
    }
    private func counter(_ snapshot: ChatRunStatusSnapshot) -> some View {
        Button { showDetails = true } label: {
            Text("\(snapshot.completedTools)/\(snapshot.totalTools)").monospacedDigit().lineLimit(1).fixedSize()
                .frame(minHeight: 36)
        }.buttonStyle(.plain)
            .accessibilityLabel("本轮工具已结束\(snapshot.completedTools)个，共\(snapshot.totalTools)个，查看详情")
    }
    private func dotColor(_ snapshot: ChatRunStatusSnapshot) -> Color {
        switch snapshot.stateKind {
        case .working: return .green
        case .waitingForConfirmation: return .yellow
        case .reconnecting: return .orange
        case .failed: return .red
        case .idle: return .gray
        case .building: return .blue
        case .installing: return .purple
        case .respringing: return .red
        case .compacting: return .cyan
        case .transferring: return .indigo
        }
    }
    private func status(_ snapshot: ChatRunStatusSnapshot) -> some View {
        Button { showDetails = true } label: {
            HStack(spacing: 4) {
                Circle().fill(dotColor(snapshot)).frame(width: 7, height: 7)
                Text(snapshot.stateTitle).lineLimit(1).minimumScaleFactor(0.8)
            }.frame(minHeight: 36)
        }.buttonStyle(.plain).accessibilityLabel("实际运行状态：" + snapshot.stateTitle)
    }
    private func rings(_ snapshot: ChatRunStatusSnapshot) -> some View {
        HStack(spacing: 5) {
            // Optional rings are inserted on the left; when there is no real
            // denominator/activity they are omitted rather than animated.
            if let concurrency = liveConcurrencyRing { ring(concurrency.fraction, color: .purple, title: "并发任务占用\(concurrency.running)/\(concurrency.limit)") }
            if let transfer = liveFileTransferRing { ring(transfer.fraction, color: .orange, title: "文件传输进度") }
            if let build = liveBuildRing { ring(build.fraction, color: .blue, title: "构建阶段进度") }
            ring(snapshot.contextFraction, color: .green, title: "上下文占用")
            ring(snapshot.toolFraction, color: .cyan, title: "本轮工具结束比例")
        }
    }

    private struct OptionalRing { let fraction: Double?; var running: Int; var limit: Int }
    private var liveConcurrencyRing: OptionalRing? {
        let sid = vm.executionControlSessionID
        let jobs = AgentJobRegistry.shared.list().filter { $0.target.parentSessionId == sid && ($0.state == .running || $0.state == .pending) }
        guard !jobs.isEmpty else { return nil }
        let limit = max(1, AgentJobRegistry.maxChildJobsPerParent)
        return OptionalRing(fraction: Double(jobs.filter { $0.state == .running }.count) / Double(limit), running: jobs.count, limit: limit)
    }
    private var liveFileTransferRing: OptionalRing? { nil }
    private var liveBuildRing: OptionalRing? { nil }
    private func ring(_ fraction: Double?, color: Color, title: String) -> some View {
        Button { showDetails = true } label: {
            ZStack {
                Circle().stroke(Color.white.opacity(0.22), lineWidth: 2.5)
                if let fraction {
                    Circle().trim(from: 0, to: min(1, max(0, fraction)))
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else { Text("—").font(.system(size: 8)).foregroundColor(.white) }
            }.frame(width: 17, height: 17).frame(height: 36)
        }.buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(fraction.map { String(format: "%.0f%%", min(1, max(0, $0)) * 100) } ?? "暂无数据")
    }
    private func hasChanges(_ snapshot: ChatRunStatusSnapshot) -> Bool {
        snapshot.addedLines != nil || snapshot.removedLines != nil
    }
    private func changes(_ snapshot: ChatRunStatusSnapshot) -> some View {
        Button { showDetails = true } label: {
            HStack(spacing: 5) {
                Text(snapshot.addedLines.map { "+\($0)" } ?? "+—")
                Text(snapshot.removedLines.map { "−\($0)" } ?? "−—")
            }.monospacedDigit().lineLimit(1).fixedSize().frame(minHeight: 36)
        }.buttonStyle(.plain).accessibilityLabel("代码变更：新增\(snapshot.addedLines.map(String.init) ?? "未知")行，删除\(snapshot.removedLines.map(String.init) ?? "未知")行")
    }
    @ViewBuilder
    private func stripMetric(_ snapshot: ChatRunStatusSnapshot) -> some View {
        if stripMetricVisible {
            if placement == .tokensInBadge { speed(snapshot) } else { tokens(snapshot) }
        }
    }
    private func tokens(_ snapshot: ChatRunStatusSnapshot) -> some View {
        Button { showDetails = true } label: {
            Text(snapshot.outputTokens.map { (snapshot.speedEstimated ? "≈" : "") + $0.formatted() + " ↓" } ?? "— ↓")
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65).frame(minHeight: 36)
        }.buttonStyle(.plain)
            .accessibilityLabel("本轮输出 Token 数，" + (snapshot.outputTokens.map { String($0) } ?? "暂无数据") + (snapshot.speedEstimated ? "，估算" : "，服务商用量"))
    }
    private func speed(_ snapshot: ChatRunStatusSnapshot) -> some View {
        Button { showDetails = true } label: {
            Text(snapshot.tokensPerSecond.map { String(format: snapshot.speedEstimated ? "≈%.1f tok/s" : "%.1f tok/s", $0) } ?? "— tok/s")
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65).frame(minHeight: 36)
        }.buttonStyle(.plain).accessibilityLabel("模型输出速度，" + (snapshot.tokensPerSecond.map { String(format: "每秒%.1f Token", $0) } ?? "暂无数据") + (snapshot.speedEstimated ? "，估算" : ""))
    }

    private var details: some View {
        NavigationView {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let snapshot = state
                List {
                    Section("实际运行状态") {
                        Text(snapshot.stateTitle)
                        if let sid = vm.sessionId { Text(health.status(sid).detail).font(.caption).foregroundColor(.secondary) }
                        Text("本轮工具：已结束\(snapshot.completedTools) / 共\(snapshot.totalTools)")
                        Text("结束包含成功、失败及取消，圆环不是整个任务的预计完成百分比。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Section("两个圆环") {
                        Text("绿色 · 上下文占用：" + percentage(snapshot.contextFraction))
                        Text("青色 · 本轮工具结束比例：" + percentage(snapshot.toolFraction))
                        Text("没有可靠分母时显示“—”，不会用时间或旋转动画伪造进度。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Section("状态条输出显示") {
                        Text(placement.detail).font(.caption).foregroundColor(.secondary)
                        Toggle("本轮输出 Token 数", isOn: Binding(
                            get: { outputTokensVisible },
                            set: { outputMetricNotice = ChatSurfacePreferences.setOutputVisible(tokens: $0) }))
                        Toggle("输出速度", isOn: Binding(
                            get: { outputSpeedVisible },
                            set: { outputMetricNotice = ChatSurfacePreferences.setOutputVisible(speed: $0) }))
                        Button {
                            ChatSurfacePreferences.swapOutputMetricPlacement()
                            outputMetricNotice = nil
                        } label: {
                            Label("交换这两项所在位置", systemImage: "arrow.left.arrow.right")
                        }
                        Text("上方玻璃徽标当前显示：\(badgeMetricVisible ? (placement == .tokensInBadge ? "本轮输出 Token 数" : "输出速度") : "已关闭")")
                            .font(.caption)
                        Text("状态条右端当前显示：\(stripMetricVisible ? (placement == .tokensInBadge ? "输出速度" : "本轮输出 Token 数") : "已关闭")")
                            .font(.caption)
                        if let outputMetricNotice {
                            Text(outputMetricNotice).font(.caption).foregroundColor(.orange)
                        }
                        Text("两处位置固定，对调只交换各自显示的值，不会把两项都放进状态条。两项至少保留一项，只能关闭其中一项；关闭后该处不占位，状态条自动收缩。数值始终来自本轮真实输出数据，没有数据时显示“—”而不是 0。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Section("代码与输出") {
                        Text("已确认新增行：" + (snapshot.addedLines.map(String.init) ?? "暂无可验证数据"))
                        Text("已确认删除行：" + (snapshot.removedLines.map(String.init) ?? "暂无可验证数据"))
                        Text("输出速度：" + (snapshot.tokensPerSecond.map { String(format: "%.1f Token/秒", $0) } ?? "暂无数据"))
                        Text(snapshot.speedEstimated ? "输出Token为估算口径，速度同步标记≈。" : "速度使用本轮已记录的输出数据。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("运行指标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showDetails = false } } }
        }.navigationViewStyle(.stack)
    }
    private func percentage(_ fraction: Double?) -> String {
        fraction.map { String(format: "%.1f%%", min(1, max(0, $0)) * 100) } ?? "暂无数据"
    }
}
