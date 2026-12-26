import SwiftUI

/// Compare the full row and the space it gets BEFORE scaleEffect, including
/// the side insets. At minimum scale a very narrow split can be under 390 pt.
private struct RunStripLayout {
    let rowWidth: CGFloat
    let scale: CGFloat
    let tight: Bool

    init(availableWidth: CGFloat) {
        let width = max(0, availableWidth)
        let minScale: CGFloat = 0.62
        scale = min(1, max(minScale, width / 390))
        rowWidth = min(760, max(390, width), width / minScale)
        tight = width < 300
    }

    func needsCompactRow(idealWidth: CGFloat) -> Bool {
        idealWidth > rowWidth
    }

    static func counterSize(compact: Bool, tall: Bool) -> CGFloat {
        if tall { return compact ? 12 : 14 }
        return compact ? 9 : 11
    }
}

private struct RunStripIdealWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A live status surface. The source artwork supplies leather/stitching only;
/// every label, dot and arc below comes from the issuing conversation.
@MainActor struct ChatRunStatusStrip: View {
    @ObservedObject var vm: AIChatViewModel
    @ObservedObject private var health = SessionConnectionHealth.shared
    /// [T-subagent-strip] 子代理任务（child job）是独立会话，父会话这边只能
    /// 从注册表看到它们是否在跑，所以状态条订阅注册表本身。
    @ObservedObject private var jobRegistry = AgentJobRegistry.shared
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var voice = VoiceOutputPlayer.shared
    /// When the compact or speech ring finished, so it can leave after a beat
    /// instead of sitting there. Neither has a real percentage — the model only
    /// exposes a boolean — so the live state is a spinning arc.
    @State private var compactFinishedAt: Date?
    @State private var speechFinishedAt: Date?
    /// When the tool ring reached full, so it can leave after the same linger
    /// instead of sitting at 100% forever.
    @State private var toolCompletedAt: Date?
    @AppStorage("chat.statusStrip.collapsed") private var collapsed = false
    private static let remarkLinger: TimeInterval = 5
    @State private var showDetails = false
    @State private var showControlPanel = false
    @State private var showAutoCompactionSettings = false
    @State private var availableWidth: CGFloat = 390
    @AppStorage(ChatSurfacePreferences.statusStripStyleKey) private var backgroundStyle = ChatSurfacePreferences.StatusStripStyle.leather.rawValue
    @AppStorage(ChatSurfacePreferences.outputTokensVisibleKey) private var outputTokensVisible = true
    @AppStorage(ChatSurfacePreferences.outputSpeedVisibleKey) private var outputSpeedVisible = true
    @AppStorage(ChatSurfacePreferences.outputMetricPlacementKey) private var outputMetricPlacement = ChatSurfacePreferences.OutputMetricPlacement.tokensInBadge.rawValue
    @State private var outputMetricNotice: String?
    /// A frozen copy of the run metrics for the details sheet. Rebuilding that
    /// List on the 1 s timeline is what made it stutter while scrolling.
    @State private var detailSnapshot: ChatRunStatusSnapshot?
    /// Opens the same picker the title bar uses, so the model can be switched

    /// Sessions running in *other* projects. The menu names them by project, and
    /// tapping only switches projects — landing on that project's list, never
    /// jumping into the chat.
    private var otherProjectRuns: [(project: DevelopmentProject, sessionID: String)] {
        let store = DevelopmentWorkspaceStore.shared
        let current = store.selectedProjectID
        var out: [(DevelopmentProject, String)] = []
        for sid in SessionActivityTracker.shared.activeSessions {
            guard let pid = store.projectID(for: sid), pid != current,
                  let project = store.projects.first(where: { $0.id == pid }) else { continue }
            if out.contains(where: { $0.1 == sid }) { continue }
            out.append((project, sid))
        }
        return out.sorted { $0.0.title < $1.0.title }
    }

    private func openProjectList(_ projectID: String) {
        DevelopmentWorkspaceStore.shared.selectedProjectID = projectID
    }
    /// without leaving the chat.
    @State private var showModelPicker = false

    private var state: ChatRunStatusSnapshot {
        ChatRunStatusMetrics.snapshot(vm: vm, connection: vm.sessionId.map { health.status($0) })
    }
    private var tall: Bool { sizeCategory.isAccessibilityCategory }

    /// The strip's own text colour. The leather artwork is dark in both modes,
    /// so it keeps white — that surface is the one thing this must not change.
    /// A native capsule follows whatever actually sits behind it: the wallpaper
    /// when one is set (blended with the system background by the surface
    /// opacity the capsule applies), otherwise the system background itself.
    /// Dark behind → white text, light behind → near-black.
    private var stripForeground: Color {
        guard backgroundStyle != ChatSurfacePreferences.StatusStripStyle.leather.rawValue else { return .white }
        let systemLuminance: Double = colorScheme == .dark ? 0 : 1
        let surface = ChatSurfacePreferences.wallpaperSurfaceOpacity
        let effective = Self.wallpaperLuminance.map { $0 * (1 - surface) + systemLuminance * surface }
            ?? systemLuminance
        return effective < 0.55 ? Color.white : Color(white: 0.07)
    }

    /// Average relative luminance of the stored wallpaper, cached per file
    /// revision so the 1 s timeline tick never re-decodes the image.
    private static var cachedWallpaperLuminance: (stamp: Date, value: Double)?
    /// [T-wallpaper-light-dark] 亮度按"当前外观真正在画的那张"算：深色壁纸
    /// 很黑时状态条要转白字，不能还去读浅色那张。
    private static var cachedWallpaperURL: URL? {
        ChatWallpaperLibrary.displayURL(for: ChatWallpaperLibrary.isDarkMode ? .dark : .light)
    }
    private static var wallpaperLuminance: Double? {
        guard let url = cachedWallpaperURL else { return nil }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let stamp = attributes[.modificationDate] as? Date else { return nil }
        if let cached = cachedWallpaperLuminance, cached.stamp == stamp { return cached.value }
        guard let image = UIImage(contentsOfFile: url.path), let source = image.cgImage else { return nil }
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixels, width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        var total = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Double(pixels[index]) / 255
            let green = Double(pixels[index + 1]) / 255
            let blue = Double(pixels[index + 2]) / 255
            total += 0.2126 * red + 0.7152 * green + 0.0722 * blue
        }
        let value = total / Double(side * side)
        cachedWallpaperLuminance = (stamp, value)
        return value
    }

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
                let layout = RunStripLayout(availableWidth: geometry.size.width)
                fittedRow(snapshot, layout: layout)
                    .font(.system(size: tall ? 14 : 11, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .foregroundColor(stripForeground)
                    .frame(width: layout.rowWidth, height: 44)
                    .scaleEffect(layout.scale, anchor: .center)
                    .frame(width: geometry.size.width, height: 44 * layout.scale)
                    .onAppear { availableWidth = geometry.size.width }
                    .onChange(of: geometry.size.width) { availableWidth = $0 }
                    .onChange(of: snapshot.toolFraction) { value in
                        if let value, value >= 0.999 { toolCompletedAt = Date() }
                        else { toolCompletedAt = nil }
                    }
            }
            .frame(height: 44 * RunStripLayout(availableWidth: availableWidth).scale)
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
            // Long press: the two panels and, while work is running, a stop.
            .contextMenu {
                Button { showControlPanel = true } label: {
                    Label("任务详情", systemImage: "bolt.fill")
                }
                Button { showDetails = true } label: {
                    Label("运行指标", systemImage: "chart.bar")
                }
                Button { showModelPicker = true } label: {
                    Label("选择模型", systemImage: "cpu")
                }
                Button { showAutoCompactionSettings = true } label: {
                    Label("自压缩设置", systemImage: "gearshape")
                }
                if vm.isProcessing || vm.isCompacting {
                    Divider()
                    Button(role: .destructive) { vm.cancel() } label: {
                        Label("停止本轮", systemImage: "stop.fill")
                    }
                }
                if !otherProjectRuns.isEmpty {
                    Section("其他项目运行中") {
                        ForEach(otherProjectRuns.indices, id: \.self) { index in
                            Button { openProjectList(otherProjectRuns[index].project.id) } label: {
                                Label(otherProjectRuns[index].project.title + "会话运行中",
                                      systemImage: "circle.fill")
                            }
                        }
                    }
                }
            }
            // Swipe left to fold the row down to just the state line, right to
            // unfold. Same gesture family as a notification, same spring.
            .simultaneousGesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                            collapsed = value.translation.width < 0
                        }
                    }
            )
        }
        // [T-strip-sheets-stable] 三个 sheet 必须挂在 TimelineView 外面。
        // 放在每秒重建的闭包里，presentation 会跟着 body 一起被拆装，
        // 「选择模型」点过一次之后就再也弹不出来。
        .sheet(isPresented: $showDetails) { details }
        .sheet(isPresented: $showControlPanel) { ChatRunControlPanel(vm: vm) }
        .sheet(isPresented: $showModelPicker) {
            SessionModelPicker(sessionId: vm.sessionId) {
                await vm.ensureSessionReturningId()
            }
        }
        .sheet(isPresented: $showAutoCompactionSettings) {
            MinisNavigationStack { ToolAutomationModeSheet(vm: vm) }
        }
    }

    /// Measure the unconstrained, full-size variant even when the compact one
    /// is visible. Never measure the shortened row to decide when to restore
    /// the ring: that would alternate layouts at every update. Works on iOS 15.
    @ViewBuilder
    private func fittedRow(_ snapshot: ChatRunStatusSnapshot, layout: RunStripLayout) -> some View {
        let line = statusLine(snapshot)
        if collapsed {
            stripRow(snapshot, line: line, compact: false, tight: layout.tight)
        } else {
            stripRow(snapshot, line: line, compact: false, tight: layout.tight)
                .fixedSize(horizontal: true, vertical: false)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: RunStripIdealWidthKey.self, value: proxy.size.width)
                    }
                }
                .hidden()
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .transaction { $0.disablesAnimations = true }
                .frame(width: layout.rowWidth, height: 44)
                .overlayPreferenceValue(RunStripIdealWidthKey.self) { idealWidth in
                    stripRow(snapshot, line: line, compact: layout.needsCompactRow(idealWidth: idealWidth),
                             tight: layout.tight)
                }
        }
    }

    private func stripRow(_ snapshot: ChatRunStatusSnapshot, line: String, compact: Bool, tight: Bool) -> some View {
        HStack(spacing: compact ? 6 : 8) {
            lightning
            separator
            if !collapsed {
                counter(snapshot, compact: compact)
                separator
            }
            status(snapshot, line: line)
            Spacer(minLength: 2)
            if !collapsed {
                rings(snapshot, compact: compact, tight: tight)
                if hasChanges(snapshot) {
                    separator
                    changes(snapshot)
                }
                if stripMetricVisible {
                    separator
                    stripMetric(snapshot)
                }
            }
        }
        .padding(.horizontal, 17)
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
        Rectangle().fill(stripForeground.opacity(0.22)).frame(width: 1, height: 18).accessibilityHidden(true)
    }
    private func counter(_ snapshot: ChatRunStatusSnapshot, compact: Bool) -> some View {
        Button { showDetails = true } label: {
            Text("\(snapshot.completedTools)/\(snapshot.totalTools)")
                .font(.system(size: RunStripLayout.counterSize(compact: compact, tall: tall),
                              weight: .medium, design: .monospaced))
                .monospacedDigit().lineLimit(1).fixedSize()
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
        case .preparing: return .orange
        case .nativeRunning: return .teal
        case .respringing: return .red
        case .compacting: return .cyan
        case .transferring: return .indigo
        case .childrenRunning: return .indigo
        case .built, .installed: return .green
        }
    }
    private func status(_ snapshot: ChatRunStatusSnapshot, line: String) -> some View {
        Button { showDetails = true } label: {
            HStack(spacing: 4) {
                Circle().fill(dotColor(snapshot)).frame(width: 7, height: 7)
                Text(line).lineLimit(1).minimumScaleFactor(0.7)
            }.frame(minHeight: 36)
        }.buttonStyle(.plain).accessibilityLabel("实际运行状态：" + line)
    }

    /// State plus whatever real numbers exist: how long this run has taken, how
    /// long the open question has left, how many prompts are waiting.
    private func statusLine(_ snapshot: ChatRunStatusSnapshot) -> String {
        var parts = [snapshot.stateTitle]
        if let elapsed = snapshot.elapsed, elapsed >= 1 {
            parts.append(Self.durationText(elapsed))
        }
        if let deadline = snapshot.awaitingDeadline {
            let left = deadline.timeIntervalSinceNow
            if left > 0 {
                parts.append(String(format: "%d:%02d", Int(left) / 60, Int(left) % 60))
            }
        }
        if snapshot.queuedPrompts > 0 {
            parts.append("待处理 \(snapshot.queuedPrompts)")
        }
        return parts.joined(separator: " · ")
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        if total < 60 { return "\(total)s" }
        if total < 3600 { return String(format: "%dm%02ds", total / 60, total % 60) }
        return String(format: "%dh%02dm", total / 3600, (total % 3600) / 60)
    }
    private func rings(_ snapshot: ChatRunStatusSnapshot, compact: Bool, tight: Bool) -> some View {
        HStack(spacing: 5) {
            // Reconnecting and attachment transfer have no measurable fraction,
            // so they spin; the rest are real proportions.
            if snapshot.state == .reconnecting { spinningRing(color: .red, title: "连接恢复中") }
            if vm.hasLoadingAttachments { spinningRing(color: .orange, title: "附件传输中") }
            if let transfer = liveFileTransferRing { ring(transfer.fraction, color: .orange, title: "文件传输进度") }
            if let build = liveBuildRing { ring(build.fraction, color: .blue, title: "构建阶段进度") }
            // [T-subagent-strip] 每个运行中的子代理一个圆环，前面标「子代理任务」。
            // 只统计 state == .running，任务结束/完成/失败后自动消失。
            if subAgentRunCount > 0 { subAgentRings(subAgentRunCount) }
            compactRingView
            speechRingView
            // Context and tool rings yield first when the row runs out of room:
            // both numbers are one tap away in 运行指标, and they reappear as
            // soon as the width comes back.
            if !compact { ring(snapshot.contextFraction, color: .green, title: "上下文占用") }
            if !tight && toolRingVisible(snapshot) {
                ring(snapshot.toolFraction, color: .cyan, title: "本轮工具结束比例")
            }
        }
    }

    /// [T-subagent-strip] 当前会话名下正在运行的子代理任务数。
    /// `parentSessionId` 只存在于 child job，父会话自己的任务不算。
    private var subAgentRunCount: Int {
        guard let sid = vm.sessionId else { return 0 }
        return jobRegistry.jobs.values.filter {
            $0.target.parentSessionId == sid && $0.state == .running
        }.count
    }

    @ViewBuilder
    private func subAgentRings(_ count: Int) -> some View {
        HStack(spacing: 4) {
            Text("子代理任务")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(stripForeground)
                .lineLimit(1)
                .fixedSize()
            // 最多画 6 个，超过的用 +N 收尾，避免状态条被挤爆。
            ForEach(0..<min(count, 6), id: \.self) { _ in
                spinningRing(color: .purple, title: "子代理任务运行中")
            }
            if count > 6 {
                Text("+\(count - 6)")
                    .font(.system(size: 10))
                    .foregroundColor(stripForeground)
            }
        }
    }

    /// A tool ring sitting at 100% has nothing left to say after a few seconds,
    /// so it leaves; it returns when work resumes or room is available again.
    private func toolRingVisible(_ snapshot: ChatRunStatusSnapshot) -> Bool {
        guard let fraction = snapshot.toolFraction, fraction >= 0.999 else { return true }
        guard let since = toolCompletedAt else { return true }
        return Date().timeIntervalSince(since) < Self.remarkLinger
    }

    private struct OptionalRing { let fraction: Double?; var running: Int; var limit: Int }
    private var liveFileTransferRing: OptionalRing? { nil }
    private var liveBuildRing: OptionalRing? { nil }

    /// Compact (orange) and read-aloud (yellow). Neither model publishes a
    /// percentage — only `isCompacting` / `isPlaying` — so a live ring spins
    /// instead of pretending to know a fraction. When the activity ends it
    /// becomes a full ring for a few seconds, then leaves.
    @ViewBuilder
    private var compactRingView: some View {
        if vm.isCompacting {
            spinningRing(color: .orange, title: "上下文压缩中")
        } else if let done = compactFinishedAt, Date().timeIntervalSince(done) < Self.remarkLinger {
            ring(1, color: .orange, title: "上下文压缩完成")
        }
    }

    @ViewBuilder
    private var speechRingView: some View {
        if voice.isPlaying {
            spinningRing(color: .yellow, title: "正在朗读")
        } else if let done = speechFinishedAt, Date().timeIntervalSince(done) < Self.remarkLinger {
            ring(1, color: .yellow, title: "朗读结束")
        }
    }

    private func spinningRing(color: Color, title: String) -> some View {
        Button { showDetails = true } label: {
            SpinningStatusRing(color: color, foreground: stripForeground)
                .frame(width: 17, height: 17).frame(height: 36)
        }.buttonStyle(.plain)
            .accessibilityLabel(title)
    }

    private func ring(_ fraction: Double?, color: Color, title: String) -> some View {
        Button { showDetails = true } label: {
            ZStack {
                Circle().stroke(stripForeground.opacity(0.22), lineWidth: 2.5)
                if let fraction {
                    Circle().trim(from: 0, to: min(1, max(0, fraction)))
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else { Text("—").font(.system(size: 8)).foregroundColor(stripForeground) }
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
            // [T-strip-token-style] 走 formatTokens，长按切「万/k」时这里跟着变。
            Text(snapshot.outputTokens.map { (snapshot.speedEstimated ? "≈" : "") + ChatSurfacePreferences.formatTokens($0) + " ↓" } ?? "— ↓")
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
            Group {
                let snapshot = detailSnapshot ?? state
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
            .onAppear { detailSnapshot = state }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { detailSnapshot = state } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("刷新运行指标")
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { showDetails = false } }
            }
        }.navigationViewStyle(.stack)
    }
    private func percentage(_ fraction: Double?) -> String {
        fraction.map { String(format: "%.1f%%", min(1, max(0, $0)) * 100) } ?? "暂无数据"
    }
}

/// A thin arc that spins while an activity has no measurable fraction. Core
/// Animation drives the rotation, so the strip's 1 s timeline does not fight it.
private struct SpinningStatusRing: View {
    let color: Color
    let foreground: Color
    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().stroke(foreground.opacity(0.22), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: 0.3)
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: spinning)
        }
        .onAppear { spinning = true }
        .accessibilityHidden(true)
    }
}
