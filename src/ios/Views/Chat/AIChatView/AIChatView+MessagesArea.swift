//
//  AIChatView+MessagesArea.swift
//  Minis - chat page (AIChatView)
//
//  AIChatView, message area: the message list container with its top inset,
//  scroll-to-top / bottom buttons, the floating tool preview, and the content
//  width cap for regular size classes.
//
//  Map of the AIChatView files: AIChatView/AIChatView.swift.
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

extension AIChatView {
    // MARK: - Messages

    /// [T-scheduled-banner] On iOS 26 the content runs behind the navigation
    /// bar and the top banners, so the list adds their height to its top
    /// inset; earlier iOS lays the list out below both.
    static func listTopInset(forTopBanners height: CGFloat) -> CGFloat {
        if #available(iOS 26, *) { return height }
        return 0
    }

    var messagesArea: some View {
        ZStack {
            CollectionViewMessageListV3(
                vm: vm,
                inputFocused: inputFocused,
                onRetryMessage: { vm.retryFromMessage($0); vm.forceScrollToBottom.send() },
                onRetryLast: { vm.retry(); vm.forceScrollToBottom.send() },
                // [T-ios-assistant-header-open-soul] Routed through the same
                // handler every `minis://` link in the transcript uses, so the
                // identity row and an agent-authored
                // `[Soul](minis://settings/soul)` link land identically —
                // no second navigation path to keep in sync.
                onOpenSoulSettings: {
                    guard let url = URL(string: "minis://settings/soul") else { return }
                    _ = handleMinisURLTap(url)
                },
                onEdit: { [self] msgId in
                    vm.editMessage(msgId)
                    inputFocused = true
                },
                onDeleteFrom: { vm.deleteFromMessage($0) },
                onWithdraw: { vm.withdrawQueuedMessage($0) },
                onResume: { vm.resume(); vm.forceScrollToBottom.send() },
                onStop: { vm.stopCurrentCommand() },
                onBrowserTakeover: { vm.browserTakeoverActive = true },
                onTakeoverDone: { vm.resumeFromBrowserTakeover() },
                onCompact: { msgId in compactConfirmMessageId = msgId },
                onRevertCompact: { Task { await vm.revertCompact() } },
                onForceSync: { [self] in
                    guard let sid = vm.sessionId else { return }
                    Task {
                        let count = await ChatStore.shared.forceSyncSession(sid)
                        if #available(iOS 17.0, *), count > 0 {
                            SyncCore.shared.scheduleSend(delay: 1)
                        }
                    }
                },
                onShareMessages: { messageId in openSharePicker(selecting: messageId) },
                maxContentWidth: maxContentWidth ?? 0,
                floatingBarHeight: floatingBarHeight,
                inputBarHeight: inputBarHeight,
                extraTopInset: Self.listTopInset(forTopBanners: topBannersHeight),
                composerLiveHeight: composerLiveHeight
            )
            // Empty/loading overlay for tap-to-dismiss-keyboard.
            // Placed BEFORE the directory timeline in the ZStack so the
            // timeline can sit on top and receive its own taps (folder-card
            // arrow buttons). Taps that miss the timeline content fall
            // through to this background overlay.
            if vm.messages.isEmpty || vm.isLoadingSession {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { inputFocused = false }
            }
            // Empty-chat onboarding tip: a single card explaining the
            // per-session vs cross-session /var/minis/ layout. Only shown
            // on a true draft (vm.sessionId == nil) — opening an existing
            // session would otherwise flash the card during the brief
            // window before its messages load. Returning users with any
            // prior chat skip the tip even on a fresh draft (so it's a
            // genuine first-launch hint).
            if vm.sessionId == nil
                && vm.messages.isEmpty
                && !vm.isLoadingSession
                && (totalSessionCount ?? Int.max) == 0 {
                EmptyChatDirectoryTimeline(onBrowse: { showFileBrowser = true })
                    .padding(.horizontal, 24)
            }
        }
        .overlay(alignment: .bottom) {
            // Open the overlay only when at least one button will actually
            // render — i.e. the gate is the OR of the two buttons' own
            // conditions. Otherwise an in-between state (e.g. far from top but
            // within one screen of the bottom, at rest) would mount an empty
            // VStack.
            if !vm.messages.isEmpty && !vm.isNearBottom {
                VStack(spacing: 10) {
                    // Up-button: walk back one user turn at a time. Visible when
                    // off the bottom AND there's still an earlier turn to jump to
                    // (isAtFirstTurn == false). Once the user has walked all the
                    // way up to the first turn, it hides — nothing further up.
                    if !vm.isAtFirstTurn {
                        Button {
                            vm.forceScrollToTop.send()
                        } label: {
                            // arrow.up.to.line: "jump to a top anchor" reads truer
                            // for the turn-walk / scroll-to-top action than a plain
                            // chevron, and distinguishes it from the down button's
                            // chevron.down. Available since iOS 16 (both our legacy
                            // and iOS 26 floors).
                            scrollFloatingButtonLabel("arrow.up.to.line")
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                    // Scroll to bottom — ORIGINAL behavior: shown whenever not
                    // near the bottom (within the 20pt nearBottom threshold), so
                    // it appears as soon as you leave the bottom.
                    Button {
                        vm.forceScrollToBottom.send()
                    } label: {
                        scrollFloatingButtonLabel("chevron.down")
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
                .padding(.trailing, 4)
                .frame(maxWidth: maxContentWidth ?? .infinity, alignment: .trailing)
                .padding(.horizontal, 12)
                .padding(.bottom, floatingControlsBottomInset)
                .animation(.easeInOut(duration: 0.2), value: vm.isNearBottom)
                .animation(.easeInOut(duration: 0.2), value: vm.isAtFirstTurn)
                .animation(.easeInOut(duration: 0.2), value: hasFloatingPreview)
                // The capsule must not cover these floating scroll-jump buttons.
                .capsuleProtectedFrame("scrollButtons")
            }
        }
        // [T-browser-download-ux-v2] Floating download button — same visual
        // family as the scroll buttons, stacked ABOVE their slot (the scroll
        // group can show up to two 36pt buttons + spacing, so offset by 92pt)
        // so the two never overlap regardless of scroll state. Hidden while
        // the session has no download records.
        .overlay(alignment: .bottom) {
            BrowserDownloadFloatingButton(sessionId: vm.sessionId ?? "") {
                showDownloadsPanel = true
            }
            .padding(.trailing, 4)
            .frame(maxWidth: maxContentWidth ?? .infinity, alignment: .trailing)
            .padding(.horizontal, 12)
            .padding(.bottom, floatingControlsBottomInset + 92)
            .animation(.easeInOut(duration: 0.2), value: hasFloatingPreview)
            .capsuleProtectedFrame("downloadButton")
        }
    }

    /// Shared label style for the floating scroll buttons (up / down).
    /// Surface lives in `FloatingCircleButtonSurface` (glass on iOS 26+).
    private func scrollFloatingButtonLabel(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(FloatingCircleButtonSurface.glyphStyle)
            .frame(width: 36, height: 36)
            .modifier(FloatingCircleButtonSurface())
    }

    // Counter and jump controls occupy distinct rows, including when the
    // preview grows, is hidden, or the keyboard changes the input height.
    private var floatingControlsBottomInset: CGFloat {
        inputBarHeight + max(12, floatingBarHeight) + 8
    }

    // MARK: - Floating Tool Preview

    @ViewBuilder
    var floatingToolPreview: some View {
        let allToolBlocks = vm.toolPreviewBlocks
        if vm.isProcessing || vm.receivedOutputTokens > 0 {
            // Text owns its measured, wrapping row; only the small badge and
            // counter share a horizontal row. The parent measures the complete
            // VStack, including Dynamic Type and multi-tool status expansion.
            VStack(alignment: .leading, spacing: 5) {
                if vm.isProcessing, let sid = vm.sessionId {
                    SessionThinkingPresentation(sessionID: sid, isProcessing: vm.isProcessing)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        if let sid = vm.sessionId { SessionDisplayConnectionBadge(sessionID: sid) }
                        badgeOutputMetric
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6).padding(.bottom, 10)
            .frame(maxWidth: maxContentWidth)
            .allowsHitTesting(false)
        }
        if !allToolBlocks.isEmpty {
            // [T-ios-crash-objectdestroy-composer-uaf] Capture `vm` itself, not
            // `self`: these closures are stored in FloatingToolBar, and a
            // captured AIChatView copy crashed in `destroy for FloatingToolBar`
            // (build 25, iOS 16.6).
            let vm = self.vm
            FloatingToolBar(toolBlocks: allToolBlocks, toolSnapshots: vm.toolSnapshots, browserPool: vm.browserTabPool, onBrowserTakeover: { [vm] in
                vm.browserTakeoverActive = true
            }, onTakeoverDone: { [vm] in
                vm.resumeFromBrowserTakeover()
            })
                .id(vm.toolPreviewGeneration)
                .frame(maxWidth: maxContentWidth)
                .padding(.horizontal, 12)

        }
        // A real layout row BELOW existing previews, not an overlay. The parent
        // measures this whole stack, lifting captions, previews and jump buttons.
        // Keep the control entry reachable before the first message as well.
        // Native activity (build / install / compact / bridge / transfer) sits
        // in the normal flow ABOVE everything else, so when it appears it
        // pushes the previews and the status strip up instead of covering them.
        ChatNativeActivityBar(vm: vm)
            .frame(maxWidth: maxContentWidth)
            .padding(.horizontal, 12)
            .padding(.top, 8)
        ChatRunStatusStrip(vm: vm)
            .frame(maxWidth: maxContentWidth)
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)
        // Context occupancy bar directly under the status strip, above the
        // composer. Same window as the send path, so its top is where
        // compaction begins.
        ChatContextProgressBar(vm: vm)
            .frame(maxWidth: maxContentWidth)
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 8)
    }

    // MARK: - Output metric placement (badge position)

    /// The badge and the status strip are two fixed places. Swapping exchanges
    /// which value each place shows; it never duplicates a value into a place.
    private var badgeOutputPlacement: ChatSurfacePreferences.OutputMetricPlacement {
        ChatSurfacePreferences.OutputMetricPlacement(rawValue: outputMetricPlacement) ?? .tokensInBadge
    }

    @ViewBuilder
    private var badgeOutputMetric: some View {
        if badgeOutputPlacement == .tokensInBadge {
            if outputTokensVisible {
                MinisReceivedTokensView(vm: vm.outputMeter, running: vm.isProcessing)
            }
        } else if outputSpeedVisible {
            // Speed reads the same run clock as the strip without rebuilding
            // a full status snapshot (tools, questions and session history).
            let output = vm.chatRunMetrics.output(now: Date())
            let snapshot = (tokensPerSecond: output.speed, speedEstimated: output.estimated)
            Text(snapshot.tokensPerSecond.map { String(format: snapshot.speedEstimated ? "≈%.1f tok/s" : "%.1f tok/s", $0) } ?? "— tok/s")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .monospacedDigit().lineLimit(1).fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 4)
                .modifier(MinisProgressGlass(cornerRadius: 16))
                .accessibilityLabel("模型输出速度，" + (snapshot.tokensPerSecond.map { String(format: "每秒%.1f Token", $0) } ?? "暂无数据") + (snapshot.speedEstimated ? "，估算" : ""))
        }
    }

    /// Whether the floating tool preview is visible.
    private var hasAnyToolBlocks: Bool {
        vm.messages.contains(where: {
            $0.role == .assistant && !$0.isCompactedHistory && $0.blocks.contains { $0.toolStatus != nil }
        })
    }

    // MARK: - Floating Speech Button

    /// Floating read-replies player control (compact ↔ expanded capsule), shown
    /// only when read-replies is enabled.
    @ViewBuilder
    // The read-replies speech capsule is now a SINGLE app-root instance (mounted
    // in MinisApp beside AudioPiPCapsule) so it persists across chat → home. No
    // per-session copy is rendered here anymore.
    var floatingSpeechButton: some View { EmptyView() }

    /// Height the floating scroll-jump button stack occupies right now (0 when
    /// hidden), used to lift the speech control so the two never overlap. Mirrors
    /// the visibility conditions of the jump-button overlay above.
    private var scrollJumpButtonsHeight: CGFloat {
        guard !vm.messages.isEmpty else { return 0 }
        // Up and down buttons now share one condition (!isNearBottom): both are
        // present together or both hidden.
        guard !vm.isNearBottom else { return 0 }
        // Sized for the TALLEST case (both buttons: 2×36 + 10 spacing = 82pt). The
        // control already rests +48pt above the buttons' baseline, so lift the
        // excess over that head start, plus a 10pt gap.
        let maxStack: CGFloat = 2 * 36 + 10
        return max(0, maxStack + 10 - 48)
    }

    /// Whether the floating tool preview is visible.
    private var hasFloatingPreview: Bool {
        hasAnyToolBlocks
    }

    /// Max content width — unconstrained in compact (portrait iPhone),
    /// capped in regular (landscape / iPad) for readability.
    var maxContentWidth: CGFloat? {
        hSizeClass == .regular ? 900 : nil
    }
}


/// Presentation only: reading either preference never starts a connection or
/// changes execution. Keep the legacy caption/badge available to other callers.
struct SessionThinkingPresentation: View {
    let sessionID: String
    let isProcessing: Bool
    @ObservedObject private var health = SessionConnectionHealth.shared
    @AppStorage(ConnectionDisplayPreferences.thinkingStyleKey)
    private var thinkingStyle = ConnectionDisplayPreferences.ThinkingStyle.minisDefault.rawValue

    private var caption: String {
        let state = health.status(sessionID)
        // Tool/native phases always win over a cosmetic model-thinking label.
        // Show every active tool on its own line, without UI truncation. Keep
        // additional native progress or connection diagnostics alongside it.
        if !state.activeTools.isEmpty {
            let tools = state.activeTools.sorted { $0.key < $1.key }
                .map { "正在执行：" + $0.value }
            return (tools.contains(state.detail) ? tools : [state.detail] + tools)
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if state.lane == .native { return state.detail }
        guard isProcessing else { return "" }
        if thinkingStyle == ConnectionDisplayPreferences.ThinkingStyle.apelin.rawValue {
            // The network layer observes a minute of real unverified waiting;
            // it never pauses/cancels the request. Short model waits keep the
            // exact native thinking wording, font and independent layout row.
            if state.detail == "正在重新连接" { return state.detail }
            if state.detail == "连接已断开" { return state.detail }
            return "正在思考…"
        }
        return "正在思考…"
    }

    var body: some View {
        Text(caption)
            // Match TypingIndicator in AssistantBlockView exactly: Ape changes
            // content only, not Minis' native font, size, weight or text color.
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(ChatColors.tertiaryText)
            .multilineTextAlignment(.leading)
            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            .transaction { $0.animation = nil }
            .accessibilityLabel(caption)
    }
}

private struct SessionDisplayConnectionBadge: View {
    let sessionID: String
    @ObservedObject private var health = SessionConnectionHealth.shared
    @AppStorage(ConnectionDisplayPreferences.iconStyleKey)
    private var iconStyle = ConnectionDisplayPreferences.IconStyle.globe.rawValue

    private var showsNativeConnection: Bool {
        iconStyle == ConnectionDisplayPreferences.IconStyle.connection.rawValue
            && health.status(sessionID).lane == .native
    }
    private var symbol: String {
        guard iconStyle == ConnectionDisplayPreferences.IconStyle.connection.rawValue else { return "globe" }
        return showsNativeConnection ? "network" : "wifi"
    }
    private var color: Color {
        let state = health.status(sessionID)
        if state.connected { return .green }
        // The network service publishes recovery only after its grace period.
        // Unverified/pending is neutral, never a premature red offline badge.
        return state.recovery ? .orange : .secondary
    }
    private var statusLabel: String {
        let state = health.status(sessionID)
        let lane = state.lane == .native ? "原生连接" : "模型连接"
        let status = state.connected ? "已验证连接" : (state.recovery ? "正在恢复连接" : "等待验证连接")
        return lane + "，" + status
    }
    var body: some View {
        HStack(spacing: 2) {
            if showsNativeConnection { Image(systemName: "desktopcomputer") }
            Image(systemName: symbol)
        }
            .font(.system(size: showsNativeConnection ? 11 : 13, weight: .medium))
            .foregroundColor(color)
            .frame(width: showsNativeConnection ? 30 : 18, height: 20)
            .fixedSize()
            .accessibilityLabel(statusLabel)
            .transaction { $0.animation = nil }
    }
}

/// Only this leaf observes the fast counter; no transcript or toolbar update
/// is needed when a new estimate arrives. Width still follows digit count.
private struct MinisReceivedTokensView: View {
    @ObservedObject var vm: ReceivedOutputMeter
    let running: Bool

    var body: some View {
        ReceivedTokensLabelHost(tokens: vm.receivedOutputTokens, runID: vm.runID,
                                running: running, estimated: vm.receivedOutputEstimated)
            .frame(width: CGFloat(vm.receivedOutputTokens.formatted(.number).count) * 8 + 13,
                   height: 20)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .modifier(MinisProgressGlass(cornerRadius: 16))
            .accessibilityLabel("本轮收到输出Token，\(vm.receivedOutputEstimated ? "估算" : "服务商用量")，\(vm.receivedOutputTokens)")
    }
}

/// Apelin ReceivedTokensView/TokenClimb pacing without importing its UI-only
/// Litext dependency. Interpolation is bounded by an actually received target;
/// the timer stops at that target and never generates output tokens itself.
private struct ReceivedTokensLabelHost: UIViewRepresentable {
    let tokens: Int
    let runID: UUID
    let running: Bool
    let estimated: Bool
    func makeUIView(context: Context) -> MinisReceivedTokensLabel { MinisReceivedTokensLabel() }
    func updateUIView(_ view: MinisReceivedTokensLabel, context: Context) {
        view.receive(tokens, runID: runID, running: running, estimated: estimated)
    }
    static func dismantleUIView(_ view: MinisReceivedTokensLabel, coordinator: ()) { view.stop() }
}

private final class MinisReceivedTokensLabel: UIView {
    private var runID: UUID?
    private var target = 0
    private var start = 0.0
    private var startTime = 0.0
    private var duration = 0.0
    private var estimated = true
    private var timer: Timer?
    private var shownText = ""
    private var digitLabels: [UILabel] = []
    private let digits = UIStackView()
    private let arrow = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        isUserInteractionEnabled = false
        clipsToBounds = true
        digits.axis = .horizontal
        digits.spacing = 0
        digits.alignment = .center
        digits.translatesAutoresizingMaskIntoConstraints = false
        arrow.text = "↓"
        arrow.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        arrow.textColor = .secondaryLabel
        arrow.translatesAutoresizingMaskIntoConstraints = false
        addSubview(digits); addSubview(arrow)
        NSLayoutConstraint.activate([
            arrow.trailingAnchor.constraint(equalTo: trailingAnchor),
            arrow.centerYAnchor.constraint(equalTo: centerYAnchor),
            arrow.widthAnchor.constraint(equalToConstant: 10),
            digits.trailingAnchor.constraint(equalTo: arrow.leadingAnchor, constant: -3),
            digits.centerYAnchor.constraint(equalTo: centerYAnchor),
            digits.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func value(at time: TimeInterval) -> Double {
        guard duration > 0 else { return Double(target) }
        return start + (Double(target) - start) * min(1, max(0, (time - startTime) / duration))
    }
    func receive(_ count: Int, runID: UUID, running: Bool, estimated: Bool) {
        self.estimated = estimated
        let now = ProcessInfo.processInfo.systemUptime
        if self.runID != runID || window == nil || UIAccessibility.isReduceMotionEnabled {
            stop(); self.runID = runID; target = count; start = Double(count); duration = 0
            draw(count); return
        }
        let pace = running ? 5.0 : 0.5 // upstream TokenClimb.running/settling
        if count != target || duration != pace {
            start = value(at: now); target = max(count, Int(start.rounded(.down)))
            startTime = now; duration = pace
        }
        tick()
    }
    private func draw(_ count: Int) {
        let next = count.formatted(.number)
        guard next != shownText else { return }
        let characters = Array(next)
        // Rebuild only if the number gains/loses a digit or a grouping mark.
        // The fixed trailing arrow and monospaced cells keep the figure steady.
        let sameLength = characters.count == digitLabels.count
        if !sameLength {
            for label in digitLabels { digits.removeArrangedSubview(label); label.removeFromSuperview() }
            digitLabels = characters.map { _ in
                let label = UILabel()
                label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
                label.textColor = .secondaryLabel
                label.textAlignment = .center
                label.clipsToBounds = true
                label.widthAnchor.constraint(equalToConstant: 8).isActive = true
                digits.addArrangedSubview(label)
                return label
            }
        }
        for (index, character) in characters.enumerated() {
            let label = digitLabels[index]
            let newText = String(character)
            if sameLength, label.text != newText, character.isNumber,
               window != nil, !UIAccessibility.isReduceMotionEnabled {
                let roll = CATransition()
                roll.type = .push
                roll.subtype = .fromTop
                roll.duration = 0.09
                roll.timingFunction = CAMediaTimingFunction(name: .easeOut)
                label.layer.add(roll, forKey: "receivedDigitRoll")
            }
            label.text = newText
        }
        shownText = next
    }
    private func tick() {
        guard window != nil else { stop(); start = Double(target); duration = 0; draw(target); return }
        let current = value(at: ProcessInfo.processInfo.systemUptime)
        draw(Int(current.rounded(.down)))
        if current >= Double(target) { stop(); return }
        if timer == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.tick() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    func stop() { timer?.invalidate(); timer = nil }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop(); start = Double(target); duration = 0; draw(target) }
    }
}
