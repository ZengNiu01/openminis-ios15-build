//
//  AIChatView+Banners.swift
//  Minis - chat page (AIChatView)
//
//  AIChatView, banners and overlays above the content: the kernel boot overlay,
//  the stacked top banners under the navigation bar (scheduled task, error
//  card, transient notice), the error card and its DEBUG "copy session data"
//  action, and the DEBUG fork (read-only) banner.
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
    // MARK: - Kernel Boot Overlay

    @ViewBuilder
    var kernelBootOverlay: some View {
        switch vm.kernelStatus {
        case .booting:
            ZStack {
                ChatColors.background
                    .ignoresSafeArea()
                VStack(spacing: 16) {
                    // Same three-dot language as SessionLoadingCard — this
                    // overlay can appear right after the loading card on a
                    // cold entry, so a system spinner here read as "the old
                    // spinner came back".
                    LoadingDotsView(dotSize: 9, color: ChatColors.secondaryText)
                        .frame(height: 20)
                    Text("Booting Kernel")
                        .font(.subheadline)
                        .foregroundStyle(ChatColors.secondaryText)
                }
            }
            .transition(.opacity)
        case .failed(let msg):
            ZStack {
                ChatColors.background
                    .ignoresSafeArea()
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
            }
            .transition(.opacity)
        default:
            EmptyView()
        }
    }

    // MARK: - Top banners  [T-error-banner-under-navbar]

    /// Everything pinned under the navigation bar, top to bottom:
    /// 1. the scheduled task's next run — it persists while the task lives,
    ///    so it stays put on top and nothing transient pushes it around;
    /// 2. the error banner — transient, dismissable, next to the content it
    ///    is about;
    /// 3. the transient notice (~4 s).
    /// One stack, one measured height, so the list's top inset covers them
    /// all and they can never overlap each other.
    @ViewBuilder
    var topBanners: some View {
        VStack(spacing: 0) {
            Color.clear.frame(width: 0, height: 0)
                .sheet(isPresented: Binding(get: { skippedCompactionDetails != nil },
                                            set: { if !$0 { skippedCompactionDetails = nil } })) {
                    if let details = skippedCompactionDetails { ChatErrorDetailsSheet(error: details) }
                }
            if vm.isCompacting || vm.toolContinuationBusy {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) { ProgressView(); Text(vm.toolContinuationBusy ? "正在整理续接上下文…" : "正在压缩…").font(.system(size: 12)); Spacer()
                        if vm.isCompacting {
                            Text(vm.compactTimingText)
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Text("\(vm.compactSummaryCharacters) 字符").font(.system(size: 10)).monospacedDigit()
                        }
                    }
                    if vm.isCompacting {
                        HStack(spacing: 6) {
                            if vm.compactSummaryStreaming { ProgressView().scaleEffect(0.7) }
                            Text(vm.compactSummaryStreaming ? "正在生成摘要，按实际输出更新…" : "等待摘要生成或保存…")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                    if vm.isCompacting && vm.compactProgressTotal > 0 {
                        Text("共 \(vm.compactProgressTotal) 条摘要")
                            .font(.system(size: 11)).monospacedDigit()
                        // [T-compact-progress] 真正的进度条：跟倒计时同一个时间轴，
                        // 每秒前进；分段压完时由条数轴（地板）顶上去，超时被兜底
                        // 延长时比例会回落。生成摘要期间也在走 —— 原来这一段
                        // 只有"字符活动条"，看不出进度。
                        CompactionProgressBar(fraction: vm.compactProgressFraction)
                        if vm.compactSummaryStreaming {
                            // 输出长度未知，只做"还在出字"的活动提示，不再当作进度。
                            SummaryCharacterActivityBar(characters: vm.compactSummaryCharacters)
                        }
                        Text(vm.compactProgressPhase).font(.system(size: 10)).foregroundStyle(.secondary)
                    } else {
                        Text(vm.isCompacting ? vm.compactProgressPhase : "正在准备新会话交接…").font(.system(size: 11))
                    }
                }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .modifier(MinisProgressGlass(cornerRadius: 16))
                    .padding(.horizontal, 10).padding(.top, 5)
                    .accessibilityElement(children: .combine)
                    .allowsHitTesting(false)
            }
            if let sid = vm.sessionId {
                ScheduledTaskBanner(sessionId: sid)
            }
            // [T-in-chat-search] Right under the navigation bar (below the
            // scheduled-task banner when the chat has one).
            if isChatSearchActive {
                ChatSearchBar(search: vm.chatSearch, onDone: {})
            }
            if let error = vm.errorMessage {
                errorBanner(error)
            }
            if let diagnostic = vm.toolCountCompactionStatusNotice {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(vm.isProcessing ? "已跳过自动压缩，正在继续当前会话" : "已跳过自动压缩，保留当前会话", systemImage: "info.circle")
                            .font(.caption)
                        Button {
                            skippedCompactionDetails = diagnostic
                            vm.dismissToolCountCompactionNotice()
                        } label: {
                            Label("查看完整详情", systemImage: "doc.text.magnifyingglass").font(.caption)
                        }.buttonStyle(.plain)
                    }
                    Spacer(minLength: 4)
                    Button("知道了") { vm.dismissToolCountCompactionNotice() }
                        .font(.caption).buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .modifier(MinisProgressGlass(cornerRadius: 16))
                .padding(.horizontal, 10).padding(.top, 5)
            }
            // Transient notice (e.g. request-level image budget
            // elision). Auto-dismisses after 7 s, the same lifetime as every
            // other in-app banner.
            if let notice = vm.transientNotice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.75))
                    .onAppear {
                        let captured = notice
                        DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                            if vm.transientNotice == captured {
                                vm.transientNotice = nil
                            }
                        }
                    }
            }
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ error: String) -> some View {
        // [T-error-detail-visible issue #368] `.top` alignment and lineLimit(8),
        // was a centered HStack with lineLimit(2). The banner shows the same
        // composed string as the bubble error — a "⚠️ <model> (<instance>):
        // <reason>" line per attempted group entry, then the real upstream
        // description last — so two lines only ever showed the trail and clipped
        // the reason. With a multi-line body the icon and the dismiss button must
        // sit at the top rather than float against the vertical centre.
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 6) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ChatErrorDetailsButton(error: error)
            }
            Spacer()
            Button { vm.errorMessage = nil } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(ChatColors.secondaryText)
                    // [T-error-card] A ~14 pt glyph was the whole target. The
                    // hit shape grows 16 pt on every side (≈ 46 x 45 pt, past
                    // the 44 pt minimum) while layout and look stay the same.
                    .contentShape(Rectangle().inset(by: -16))
            }
            // [T-ios-voiceover-labels] Otherwise announced as "xmark".
            .accessibilityLabel(Text("Dismiss error", comment: "VoiceOver label for the button that dismisses the error banner"))
        }
        .contentShape(Rectangle())
        .onLongPressGesture {
            UIPasteboard.general.string = error
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        }
        // [T-error-card] Same card as the scheduled-task banner it stacks
        // with (ScheduledTaskBanner): 12 pt side margins, 14 pt continuous
        // corners, material, hairline, soft shadow — in red instead of amber.
        // The material also keeps list text from showing through on iOS 26,
        // where the list scrolls under the top banners.
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial)
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.red.opacity(0.08))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.28), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.08), radius: 10, x: 0, y: 3)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    #if DEBUG
    /// Build a JSON representation of the full agent conversation history and copy it.
    func copySessionDataToClipboard() {
        Task {
            guard let sid = vm.sessionId else {
                UIPasteboard.general.string = "(no session)"
                return
            }
            let rawMessages = await ChatStore.shared.loadMessages(sessionId: sid)
            var entries: [[String: Any]] = []
            for msg in rawMessages {
                var partsJson: [[String: Any]] = []
                for part in msg.parts {
                    switch part {
                    case .text(let text):
                        partsJson.append(["type": "text", "text": text])
                    case .toolUse(let tu):
                        // Parse input JSON string back to dict for clean output
                        let inputObj = (try? JSONSerialization.jsonObject(
                            with: Data(tu.input.utf8))) ?? tu.input
                        partsJson.append(["type": "tool_use", "id": tu.toolUseId,
                                          "name": tu.name, "input": inputObj])
                    case .toolResult(let tr):
                        partsJson.append(["type": "tool_result", "tool_use_id": tr.toolUseId,
                                          "output": tr.output, "is_error": !tr.success])
                    case .mediaRef(let ref):
                        partsJson.append(["type": "media", "mime": ref.mimeType,
                                          "file": ref.originalFileName ?? ref.relativePath])
                    }
                }
                var entry: [String: Any] = [
                    "role": msg.role.rawValue,
                    "parts": partsJson,
                    "created": ISO8601DateFormatter().string(from: msg.createdAt)
                ]
                if let usage = msg.tokenUsage {
                    entry["usage"] = [
                        "input_tokens": usage.inputTokens,
                        "output_tokens": usage.outputTokens,
                        "cache_creation_tokens": usage.cacheCreationTokens,
                        "cache_read_tokens": usage.cacheReadTokens
                    ]
                }
                entries.append(entry)
            }
            if let data = try? JSONSerialization.data(withJSONObject: entries,
                                                      options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                UIPasteboard.general.string = str
            }
        }
    }
    #endif

    // MARK: - Fork Banner (Read-Only Mode)

    #if DEBUG
    var forkBanner: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Image(systemName: "eye")
                    .foregroundStyle(.secondary)
                Text("Read-only session from another device")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    guard let sid = sessionId, let devId = remoteDeviceId else { return }
                    Task {
                        if let forked = await SessionForkManager.shared.forkSession(
                            remoteSessionId: sid, remoteDeviceId: devId
                        ) {
                            // Navigate to the forked session
                            NotificationCenter.default.post(
                                name: .sessionDidCreate,
                                object: forked.id,
                                userInfo: ["navigate": true]
                            )
                        }
                    }
                } label: {
                    Label("Fork to Continue", systemImage: "arrow.branch")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }
    #endif
}


/// [T-compact-progress] 时间轴进度条的小外壳：只在没开「减弱动态效果」时做
/// 1 秒线性补间，让每秒一格的更新看起来是连续前进而不是跳格。
private struct CompactionProgressBar: View {
    let fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ProgressView(value: min(1, max(0, fraction)), total: 1)
            .progressViewStyle(.linear)
            .animation(reduceMotion ? nil : .linear(duration: 1), value: fraction)
            .accessibilityLabel("压缩进度")
            .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded()))%")
    }
}

/// A cyclic activity marker driven only by real summary text. One track pass
/// represents 1,024 received characters, never "percent complete". With no
/// incoming text its position remains still; VoiceOver reads the exact count.
private struct SummaryCharacterActivityBar: View {
    let characters: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geometry in
            let markerWidth = min(64, max(20, geometry.size.width * 0.18))
            let travel = max(0, geometry.size.width - markerWidth)
            let position = CGFloat(max(0, characters) % 1024) / 1024
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Capsule().fill(LinearGradient(colors: [.accentColor.opacity(0.25), .accentColor],
                                              startPoint: .leading, endPoint: .trailing))
                    .frame(width: markerWidth)
                    .offset(x: travel * position)
                    .animation(reduceMotion ? nil : .linear(duration: 0.22), value: characters)
            }.clipped()
        }
        .frame(height: 5)
        .accessibilityLabel("摘要生成活动进度，已收到\(characters)字符，总长度未知")
        .accessibilityValue("\(characters)字符")
    }
}

/// Native glass on iOS26; translucent material with hairline on iOS15–25.
/// Reduce Transparency deliberately uses a solid, readable system surface.
struct MinisProgressGlass: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content.background(shape.fill(Color(UIColor.secondarySystemBackground)))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        }
    }
}
