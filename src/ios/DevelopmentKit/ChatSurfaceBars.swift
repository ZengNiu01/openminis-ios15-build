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
    @AppStorage("chat.background.revision") private var wallpaperRevision = 0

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
                    .effectiveContextProgressLimit(native: vm.currentModelContextWindow ?? 0).isUserCap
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
                .accessibilityLabel("上下文占用 \(Int(fraction * 100))%，已用 \(usage.usedTokens) Token，上限 \(usage.windowTokens) Token")
                .sheet(isPresented: $showControlPanel) { ChatRunControlPanel(vm: vm) }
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

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let live = activities
            // Keep a ring listed once it has been seen running, so the row
            // survives the transition that ends it. Filtering on `active` alone
            // removed the row before the change handler could observe the flip,
            // and the finished state never appeared.
            let visible = live.filter { $0.active || seenActive.contains($0.id) }
            if !visible.isEmpty {
                HStack(spacing: 14) {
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
                    for activity in live where activity.active {
                        seenActive.insert(activity.id)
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
