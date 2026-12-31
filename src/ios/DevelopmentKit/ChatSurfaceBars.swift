import SwiftUI

/// The composer-side context bar (the screenshot's "上下文 ── 52% · 68.0k").
///
/// It measures against the SAME window the send path uses, including the
/// optional progress cap from the lightning panel, so the bar's top and the
/// point where compaction starts are the same number. The four colour stages
/// are presentation only: no colour ever changes execution.
struct ChatContextProgressBar: View {
    @ObservedObject var vm: AIChatViewModel
    @State private var showControlPanel = false
    @State private var showModelPicker = false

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
    @AppStorage("chat.background.revision") private var wallpaperRevision = 0
    /// Same defaults key the lightning panel writes, so the two never disagree.
    @AppStorage(ChatSurfacePreferences.tokenDisplayStyleKey) private var tokenStyleRaw = ChatSurfacePreferences.TokenDisplayStyle.kilo.rawValue

    private func stageColor(_ fraction: Double) -> Color {
        if fraction >= 0.95 { return .red }
        if fraction >= 0.80 { return .orange }
        if fraction >= 0.60 { return .yellow }
        return .green
    }

    private func tokensText(_ tokens: Int) -> String {
        // One formatter for every place that shows a token count, so the bar and
        // the limit page cannot disagree about the same number.
        ChatSurfacePreferences.formatTokens(tokens)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            if let usage = vm.contextUsage, usage.windowTokens > 0 {
                let fraction = min(1, max(0, usage.fraction))
                // Same predicate the lightning panel uses, so a yellow label here
                // always matches a yellow value there.
                let customCapActive = ChatSurfacePreferences
                    .effectiveContextProgressLimit(native: vm.resolveCurrentEntry()?.model.contextWindowTokens ?? 0,
                                                   scope: vm.projectSettingsScope).isUserCap
                Button { showControlPanel = true } label: {
                    HStack(spacing: 8) {
                        Text("上下文")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(customCapActive ? Color.yellow : ChatColors.secondaryText)
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.10))
                                Capsule()
                                    .fill(stageColor(fraction))
                                    .frame(width: max(5, geometry.size.width * fraction))
                            }
                        }
                        .frame(height: 5)
                        Text(String(format: "%.0f%% · %@", fraction * 100, tokensText(usage.usedTokens)))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(ChatColors.secondaryText)
                            .fixedSize()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background(Capsule().fill(ChatColors.background.opacity(ChatSurfacePreferences.wallpaperSurfaceOpacity)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                // Long press: switch the suffix right here, or open the panel.
                .contextMenu {
                    Section("Token 后缀") {
                        ForEach(ChatSurfacePreferences.TokenDisplayStyle.allCases, id: \.self) { style in
                            Button {
                                ChatSurfacePreferences.setTokenDisplayStyle(style)
                                tokenStyleRaw = style.rawValue
                            } label: {
                                if tokenStyleRaw == style.rawValue {
                                    Label(style.title, systemImage: "checkmark")
                                } else {
                                    Text(style.title)
                                }
                            }
                        }
                    }
                    Button { showModelPicker = true } label: {
                        Label("选择模型", systemImage: "cpu")
                    }
                    Button { showControlPanel = true } label: {
                        Label("运行指标", systemImage: "chart.bar")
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
                .accessibilityLabel("上下文占用 \(Int(fraction * 100))%，已用 \(usage.usedTokens) Token，上限 \(usage.windowTokens) Token")
                .sheet(isPresented: $showControlPanel) { ChatRunControlPanel(vm: vm) }
                .sheet(isPresented: $showModelPicker) {
                    ChatModelPickerHost(vm: vm, sessionId: vm.sessionId).equatable()
                }
            }
        }
    }
}

/// A separate strip for native activity — build, install, compaction, native
/// bridge and file transfer. It sits in the normal layout flow above the
/// previews, so it never overlaps them; it appears only while one of those is
/// really happening and hides 30 s after the last one finishes.
struct ChatNativeActivityBar: View {
    @ObservedObject var vm: AIChatViewModel
    @ObservedObject private var center = SessionAttentionCenter.shared
    @ObservedObject private var health = SessionConnectionHealth.shared
    /// Rings that finished and stay on screen until the next message is sent.
    /// A time-based fade made a completed build vanish mid-read; tying it to the
    /// next send keeps the result visible exactly as long as the user is still
    /// on this turn's result. One set covers both: a ring is drawn as finished
    /// whenever it is listed here but no longer active.
    @State private var seenActive: Set<String> = []
    /// When each ring finished, so it can leave on its own delay instead of
    /// waiting for the next message.
    @State private var finishedAt: [String: Date] = [:]
    /// When every ring finished, so the whole bar retires a few seconds later.
    @State private var allFinishedAt: Date?
    private static let ringLinger: TimeInterval = 5
    private static let barLinger: TimeInterval = 7

    private struct Activity {
        let id: String
        let title: String
        let color: Color
        let active: Bool
    }

    private var activities: [Activity] {
        let sessionID = vm.sessionId
        let kinds = Set(center.events.filter { $0.sessionID == sessionID }.map(\.kind))
        let status = vm.sessionId.map { health.status($0) }
        return [
            Activity(id: "build", title: "构建", color: .yellow, active: kinds.contains("build")),
            Activity(id: "install", title: "安装", color: .pink, active: kinds.contains("install")),
            Activity(id: "environment", title: "准备", color: .orange, active: kinds.contains("environment")),
            Activity(id: "nativeRun", title: "原生命令", color: .teal, active: kinds.contains("nativeRun")),
            Activity(id: "compact", title: "压缩", color: .mint, active: vm.isCompacting),
            Activity(id: "bridge", title: "原生桥接", color: .teal, active: status?.lane == .native && status?.requesting == true),
            Activity(id: "transfer", title: "传输", color: .brown, active: vm.hasLoadingAttachments),
        ]
    }

    /// One ring per allowed child-job slot, filled while a job runs, plus the
    /// live count. Moved here from the status strip: a per-job count reads
    /// better as separate rings than as one fraction.
    private var concurrencyRings: some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) {
                ForEach(0..<concurrency.limit, id: \.self) { index in
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2)
                        if index < concurrency.running {
                            Circle().stroke(Color.purple.opacity(0.9), lineWidth: 2)
                        }
                    }
                    .frame(width: 12, height: 12)
                }
            }
            Text("并发数:\(concurrency.total)")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(ChatColors.secondaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("并发任务 \(concurrency.total)，运行中 \(concurrency.running)，上限 \(concurrency.limit)")
    }

    /// One ring per allowed child-job slot: filled while a job runs. Kept next
    /// to the activity rings so the bar answers "what is running" in one row.
    private var concurrency: (running: Int, total: Int, limit: Int) {
        let sid = vm.executionControlSessionID
        let jobs = AgentJobRegistry.shared.list().filter {
            $0.target.parentSessionId == sid && ($0.state == .running || $0.state == .pending)
        }
        let limit = max(1, AgentJobRegistry.maxChildJobsPerParent)
        return (jobs.filter { $0.state == .running }.count, jobs.count, limit)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let live = activities
            // Keep a ring listed once it has been seen running, so the row
            // survives the transition that ends it; then let it go after its own
            // linger instead of holding the bar until the next message.
            let visible = live.filter { activity in
                guard activity.active || seenActive.contains(activity.id) else { return false }
                guard !activity.active, let finished = finishedAt[activity.id] else { return true }
                return now.timeIntervalSince(finished) < Self.ringLinger
            }
            // Once every ring has finished the bar retires a few seconds later; a bar that
            // never had a ring must not appear at all.
            let barAlive = allFinishedAt.map { now.timeIntervalSince($0) < Self.barLinger } ?? true
            if (!visible.isEmpty || allFinishedAt != nil) && barAlive {
                HStack(spacing: 14) {
                    if concurrency.total > 0 { concurrencyRings }
                    ForEach(visible, id: \.id) { activity in
                        HStack(spacing: 5) {
                            ZStack {
                                Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2)
                                if activity.active {
                                    Circle()
                                        .trim(from: 0, to: 0.72)
                                        .stroke(activity.color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                } else {
                                    // Finished: a full ring. The solid dot this
                                    // used to draw read as a ring that stopped
                                    // short, so "done" looked unfinished.
                                    Circle().stroke(activity.color.opacity(0.85), lineWidth: 2)
                                }
                            }
                            .frame(width: 14, height: 14)
                            Text(activity.title)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(ChatColors.secondaryText)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(Capsule().fill(ChatColors.background.opacity(ChatSurfacePreferences.wallpaperSurfaceOpacity)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6))
                .accessibilityElement(children: .combine)
                .onAppear {
                    for activity in live where activity.active {
                        seenActive.insert(activity.id)
                    }
                }
                .onChange(of: live.map { "\($0.id)=\($0.active)" }) { _ in
                    let now = Date()
                    for activity in live where activity.active {
                        seenActive.insert(activity.id)
                        finishedAt.removeValue(forKey: activity.id)
                    }
                    for activity in live where !activity.active {
                        if finishedAt[activity.id] == nil { finishedAt[activity.id] = now }
                    }
                    if live.contains(where: { $0.active }) {
                        allFinishedAt = nil
                    } else if allFinishedAt == nil {
                        allFinishedAt = now
                    }
                }
            }
        }
        // Outside the conditional: the bar may be hidden when the next message
        // is sent, and a modifier on the hidden branch would never fire.
        .onChange(of: vm.sessionId) { _ in
            // A finished ring belongs to the previous conversation and must
            // not leak into the next one.
            seenActive.removeAll()
        }
        .onChange(of: vm.isProcessing) { processing in
            if processing {
                // A new turn starts: drop the finished rings so the row shows
                // only what this turn is actually doing.
                seenActive.removeAll()
            }
        }
    }
}
