import SwiftUI
import UIKit

/// Full diagnostics live in a separate scrollable sheet. Opening it never grows
/// a hosted message cell, so collection-view height caches stay valid.
struct ChatErrorDetailsButton: View {
    let error: String
    @State private var showingDetails = false

    var body: some View {
        Button { showingDetails = true } label: {
            Label("查看完整详情", systemImage: "doc.text.magnifyingglass")
                .font(.caption)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chatErrorDetails")
        .overlay {
            Color.clear.frame(width: 0, height: 0)
                .sheet(isPresented: $showingDetails) {
                    ChatErrorDetailsSheet(error: error)
                }
        }
    }
}

struct ChatErrorDetailsSheet: View {
    let error: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        MinisNavigationStack {
            ScrollView {
                Text(error)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("完整诊断详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("复制全部") { UIPasteboard.general.string = error }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Context-menu preview

/// Opaque rounded-card preview shown under a message's long-press context menu.
///
/// [T-ios-longpress-menu-preview-background] The message cells are hosted with a
/// clear background (host.view / cell backgroundColor = .clear), and the message
/// `.contextMenu`s are attached either to a zero-size `Color.clear` overlay
/// (assistant block/footer) or to a bubble whose fill is the translucent
/// `tertiarySystemFill` (user). Without an explicit `preview:`, SwiftUI snapshots
/// that (transparent) attached view, so the long-press preview platter shows
/// through to the messages below — the reported "transparent preview" bug.
///
/// Supplying this as the `.contextMenu(preview:)` gives the platter an opaque
/// `systemBackground` rounded card with the message text, so it reads as a
/// floating card. System colors only, so dark mode stays correct.
///
/// [T-ios-longpress-preview-full-content-card] The earlier version hard-capped
/// the text at 1500 chars with a trailing "…", which is what users saw as a
/// "truncated" preview on long assistant messages. It now renders the FULL
/// message content inside a vertical ScrollView: short messages size to their
/// content, long ones are capped to a fraction of the screen height and scroll
/// inside the platter, so the preview is both opaque
/// and complete. An explicit measured height is required because a ScrollView
/// has no intrinsic height — without it the context-menu platter would collapse.
struct MessageContextMenuPreview: View {
    let text: String

    /// [T-ios-usermsg-preview-adaptive-width] Width is now a CAP, not a fixed
    /// size. A short user bubble ("ok") previously lifted into a full 360pt
    /// platter; the platter now hugs the laid-out text width (measured by the
    /// same GeometryReader that already measured height) and only long lines
    /// wrap at this cap, iMessage-style.
    private let maxCardWidth: CGFloat = 360
    /// Long messages cap the platter to this fraction of screen height and
    /// scroll inside; short messages size to content (min of the two).
    private var maxCardHeight: CGFloat { UIScreen.main.bounds.height * 0.55 }

    @State private var contentSize: CGSize = .zero

    /// [T-ios-ctxmenu-preview-watchdog] Hard cap on the characters handed to
    /// the preview's `Text`.
    ///
    /// This platter is a lift-to-peek preview: it is capped to 55% of screen
    /// height and scrolls, so only the first screenful is ever readable. But
    /// the `Text` was given the WHOLE reply, and the `GeometryReader` below
    /// forces SwiftUI to typeset all of it through CoreText — on the main
    /// thread — just to produce `contentSize`. Cost is super-linear in length.
    /// Measured at this exact font (16.5pt) and wrap width (360 - 2*16 = 328pt):
    ///
    ///      4,000 chars   0.25s
    ///      8,000 chars   0.98s
    ///     12,000 chars   1.63s
    ///     20,000 chars   4.50s
    ///     24,000 chars   6.48s     <- the reported 5591ms hang lands here
    ///     30,000 chars  10.14s
    ///     40,000 chars  17.96s
    ///
    /// which is the issue #284 foreground SIGKILL: a long reply, a main-thread
    /// hang of 5591ms in CTLineCreateWithAttributedString ->
    /// ResolvedStyledText.draw, watchdog kill, memory normal (not an OOM).
    ///
    /// Note the cost is driven by LENGTH, not by LaTeX: raw LaTeX source
    /// measured FASTER than prose at equal length (40,000 chars of formula
    /// source = 0.178s), because its long unspaced backslash runs produce far
    /// fewer line-break opportunities than CJK, where nearly every character is
    /// a break candidate. The reporter's LaTeX-heavy reply was simply a long
    /// one. Capping the string keeps this flat at ~0.06s for any input size.
    private static let maxPreviewChars = 2000

    var body: some View {
        let shown = text.isEmpty ? " " : String(text.prefix(Self.maxPreviewChars))
        ScrollView(.vertical, showsIndicators: true) {
            // No `.frame(maxWidth: .infinity)` here — the Text must report its
            // NATURAL width so short messages yield a narrow platter. The wrap
            // width comes from the ScrollView's width (the outer .frame below),
            // which starts at the cap and shrinks to the measured content.
            Text(shown)
                .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
                .foregroundStyle(ChatColors.primaryText)
                .multilineTextAlignment(.leading)
                .padding(16)
                .background(
                    // Measure the laid-out text size so the platter can hug
                    // content (short) or cap + wrap/scroll (long).
                    GeometryReader { geo in
                        Color.clear
                            .preference(key: PreviewContentSizeKey.self, value: geo.size)
                    }
                )
        }
        .onPreferenceChange(PreviewContentSizeKey.self) { contentSize = $0 }
        // Size = content size, capped. Falls back to the caps until the first
        // measurement lands so the platter never collapses to zero. The small
        // width floor keeps an (attachment-only) empty-text preview from
        // rendering as a sliver.
        .frame(
            width: contentSize.width > 0 ? min(max(contentSize.width, 60), maxCardWidth) : maxCardWidth,
            height: contentSize.height > 0 ? min(contentSize.height, maxCardHeight) : maxCardHeight
        )
        .modifier(ContextMenuPreviewSurface())
    }
}

/// Background for the long-press preview platter.
///
/// Matches `UserBubbleSurface` so lifting a bubble doesn't jump from Liquid
/// Glass to a flat colour card — the shape (`RoundedRectangle(cornerRadius: 18)`,
/// non-`.continuous`) is deliberately the same one the bubble and the row's
/// `.contentShape(.contextMenuPreview, …)` already use.
///
/// **The opaque base stays.** [T-ios-longpress-menu-preview-background] exists
/// because the platter was showing through to the messages underneath: cells are
/// hosted on a clear background and the menus hang off either a zero-size
/// `Color.clear` overlay or a `tertiarySystemFill` bubble, so SwiftUI's snapshot
/// of the attached view was effectively transparent. Glass is a translucent
/// material, so using it ALONE would risk re-opening exactly that bug. Painting
/// it over `ChatColors.background` keeps the platter opaque no matter what the
/// system composites behind it, while the material still supplies the glass
/// highlight and edge that make it read as continuous with the bubble.
private struct ContextMenuPreviewSurface: ViewModifier {
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 18)
    }

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                // Opaque floor first — see the note above.
                .background(shape.fill(ChatColors.background))
                .glassEffect(.regular, in: shape)
        } else {
            content.background(ChatColors.background)
        }
        #else
            content.background(ChatColors.background)
        
        #endif
    }
}

/// Preference key carrying the laid-out preview text size up to the platter.
/// Background for the user message bubble.
///
/// Two states that must stay tellable apart at a glance:
///
///  - **Sent** (`isQueued == false`) — Liquid Glass on iOS 26+. These bubbles
///    scroll over other messages, images and code blocks, so the material has
///    genuinely varied content to sample; this is the case glass is for, the
///    same as the tool-status bar and unlike `FolderSurface`, which had to fall
///    back to a sampled constant for want of anything behind it.
///  - **Queued** (`isQueued == true`) — deliberately NOT glass, on either OS.
///    Glass reads as a settled, physical surface, which is the opposite of what
///    a not-yet-sent message means. It keeps the existing empty fill + dashed
///    border, so "queued" still looks provisional next to the solid glass of
///    everything already sent.
///
/// The text is the modified content rather than an `.overlay`, which is what
/// keeps it above the material: `.glassEffect` composites the material over the
/// view it modifies, so an overlaid label would be painted underneath it and
/// disappear (the FAB regression).
/// [T-multi-select-share] True while chat rows are drawn for the share picker or an
/// export: surfaces that only the live compositor can draw (Liquid Glass) fall back
/// to their plain fill, so an offscreen `layer.render` still shows them.
private struct ChatSnapshotRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var chatSnapshotRendering: Bool {
        get { self[ChatSnapshotRenderingKey.self] }
        set { self[ChatSnapshotRenderingKey.self] = newValue }
    }
}

private struct UserBubbleSurface: ViewModifier {
    let isQueued: Bool
    @Environment(\.chatSnapshotRendering) private var snapshotRendering

    /// Matches `.contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18))`
    /// on the row exactly — including the default (non-`.continuous`) corner
    /// style. A `.continuous` bubble against a circular-arc preview clip would
    /// show the corners subtly change shape as the long-press lift begins.
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 18)
    }

    func body(content: Content) -> some View {
        if isQueued {
            // Provisional look, identical on every OS version.
            content
                .background(shape.fill(Color.clear))
                .overlay(
                    shape
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .foregroundStyle(ChatColors.secondaryText.opacity(0.5))
                )
        } else {
            sentBubble(content)
        }
    }

    @ViewBuilder
    private func sentBubble(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !snapshotRendering {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(shape.fill(ChatColors.userBubble))
        }
        #else
        content.background(shape.fill(ChatColors.userBubble))
        #endif
    }
}

private struct PreviewContentSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value = CGSize(width: max(value.width, next.width), height: max(value.height, next.height))
    }
}

// MARK: - Chat Message Row

struct ChatMessageRow: View {
    @ObservedObject var message: ChatMessage
    /// Only the actively streaming message needs vm access (for typing indicator & stop button).
    let isActiveMessage: Bool
    var commandStartTime: Date?
    var onStop: (() -> Void)?
    var onRetry: (() -> Void)?
    var onEdit: (() -> Void)?
    /// [T-ios-delete-from-message] Delete this user message and everything
    /// after it. Only set for non-queued user bubbles when idle.
    var onDeleteFrom: (() -> Void)?
    var onWithdraw: (() -> Void)?
    var autoRetryAttempt: Int = 0
    var autoRetryCountdown: Int = 0
    var canResume: Bool = false
    var onResume: (() -> Void)?
    var onCompact: (() -> Void)?
    var onShareMessages: (() -> Void)?
    /// Read this whole reply aloud from the start (clears any in-progress TTS).
    /// Wired from AIChatView (which owns the view model). Disabled while the
    /// message is still streaming to avoid fighting the live streaming TTS.
    var onReadAloud: (() -> Void)?
    /// When set, presents the compact summary sheet outside the cell tree (V3).
    /// Falls back to a local .sheet when nil (non-V3 / standalone usage).
    var onShowCompactSummary: ((String) -> Void)?
    /// Triggers AIChatViewModel.revertCompact(). Wired from AIChatView so the
    /// row + sheet stay free of view-model imports.
    var onRevertCompact: (() -> Void)?
    var browserPool: BrowserTabPool?
    var toolSnapshots: [ToolSnapshotItem] = []
    @State private var showUsage = false
    @State private var showCompactSummary = false
    /// [T-ios-delete-from-message] Confirmation gate for the suffix delete.
    @State private var showDeleteFromConfirm = false
    /// Two-phase token usage reveal: space expands first, then content fades in.
    @State private var usageContentVisible = false
    /// Row frame in window coordinates — used to gate token-usage tap to bottom zone.
    @State private var rowFrameInWindow: CGRect = .zero
    private let usageTapLogger = AppLogger(category: "UsageTap")
    /// ID of the block currently highlighted after a copy action.
    @State private var highlightedBlockId: UUID?
    /// The tool block whose detail sheet is currently presented.
    /// Lifted out of ToolCapsuleView so ForEach item changes don't reset it.
    @State private var detailBlock: AssistantBlock?
    /// [T-in-chat-search] Highlights and the "Search in Chat" opener; nil
    /// outside the message list.
    @Environment(\.chatSearchHighlights) private var searchHighlights

    /// [T-in-chat-search] Key of this message's text for the search.
    private func searchKey(_ field: ChatSearchField = .body) -> ChatSearchUnitKey {
        ChatSearchUnitKey(messageId: message.id, blockId: nil, field: field)
    }

    /// All text block contents joined, for "Copy All".
    private var fullReplyText: String {
        message.blocks
            .filter { if case .text = $0.kind { return true }; return false }
            .map(\.content)
            .joined(separator: "\n\n")
    }

    /// Full message including tool calls and their results, for clipboard export.
    private var fullMessageText: String {
        var parts: [String] = []
        for block in message.blocks {
            switch block.kind {
            case .text:
                if !block.content.isEmpty { parts.append(block.content) }
            case .shellTool(let command):
                let cmd = command.isEmpty ? block.toolDescription : command
                var s = "$ \(cmd)"
                if !block.content.isEmpty {
                    // content is "$ cmd\noutput…", strip the command line
                    let output = block.content.hasPrefix("$ ") ?
                        String(block.content.drop(while: { $0 != "\n" }).dropFirst()) : block.content
                    if !output.isEmpty { s += "\n\(output)" }
                }
                parts.append(s)
            case .fileReadTool(let path):
                parts.append("Read: \(path)\n\(block.content)")
            case .fileWriteTool(let path):
                parts.append("Write: \(path)\n\(block.content)")
            case .fileEditTool(let path):
                parts.append("Edit: \(path)\n\(block.content)")
            case .browserTool(let action):
                parts.append("Browser: \(action)\n\(block.content)")
            case .readImageTool(let path):
                parts.append("Image: \(path)")
            case .memoryTool(let action):
                parts.append("Memory: \(action)\n\(block.content)")
            case .delegateTool(let title):
                parts.append("Agent: \(title)\n\(block.content)")
            case .userAskTool:
                // [T-user-ask] Copy the questions and the result, not the UI.
                parts.append("Asked: \(UserAskCardModel.questionsSummary(block))\n\(block.content)")
            case .thinking:
                if !block.content.isEmpty { parts.append("[Thinking]\n\(block.content)") }
            case .info:
                if !block.content.isEmpty { parts.append(block.content) }
            }
        }
        return parts.joined(separator: "\n\n")
    }

    var body: some View {
        switch message.role {
        case .user:
            if let callback = message.agentCallback {
                AgentCallbackCellView(callback: callback, sessionId: nil)
                    .environment(\.chatSearchMessageId, message.id)
                    .opacity(message.isCompactedHistory ? 0.5 : 1.0)
            } else {
                userRow
                    .opacity(message.isCompactedHistory ? 0.5 : 1.0)
            }
        case .assistant:
            assistantRow
                .opacity(message.isCompactedHistory ? 0.5 : 1.0)
        case .compactDivider:
            compactDividerRow
        case .systemInfo:
            systemDividerRow(icon: message.isCompactLoading ? nil : (message.systemIcon ?? "info.circle"),
                             loading: message.isCompactLoading, compact: false)
        }
    }

    // MARK: Compact Divider Row

    private var compactDividerRow: some View {
        HStack(spacing: 10) {
            VStack { Divider() }
            HStack(spacing: 5) {
                if message.isCompactLoading {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 10))
                }
                SearchHighlightText(message.content, key: searchKey())
                    .font(.system(size: 12, weight: .medium))
                if !message.isCompactLoading && message.compactSummary != nil {
                    Button {
                        let summary = message.compactSummary ?? ""
                        if let onShowCompactSummary {
                            onShowCompactSummary(summary)
                        } else {
                            showCompactSummary = true
                        }
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            VStack { Divider() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .sheet(isPresented: $showCompactSummary) {
            CompactSummarySheet(summary: message.compactSummary ?? "", onRevert: onRevertCompact)
        }
    }

    // MARK: System Divider Row

    /// Shared divider-style row for system info messages.
    private func systemDividerRow(icon: String?, loading: Bool, compact: Bool) -> some View {
        HStack(spacing: 10) {
            VStack { Divider() }
            HStack(spacing: 5) {
                if loading {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10))
                }
                SearchHighlightText(message.content, key: searchKey())
                    .font(.system(size: 12, weight: .medium))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
            // [T-browser-download-ux-v4] No .lineLimit(1).fixedSize() here:
            // fixedSize forced the text to its full ideal width, so a long
            // systemInfo line (e.g. pre-v3 "Downloaded … to /var/minis/… —
            // minis://…" rows persisted in history) overflowed BOTH screen
            // edges from this centered row. layoutPriority keeps the flexible
            // dividers from squeezing the text; past the available width the
            // text wraps (UIKit breaks unspaced tokens like paths/URLs
            // mid-word) instead of clipping.
            .layoutPriority(1)
            VStack { Divider() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, compact ? 16 : 6)
    }

    // MARK: User Row

    /// User message text without the `<user-attached-files>` metadata and
    /// without any `<system-reminder>` note meant for the model (e.g. the
    /// answer to a deferred user_ask) - [T-user-bubble-reminder-strip].
    private var userDisplayText: String {
        // [T-in-chat-search] The search reads the bubble through this same
        // function (ChatSearchDisplayText.userBubble).
        SystemReminderStripper.userBubbleText(message.content)
    }

    private var userRow: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 60)

            VStack(alignment: .trailing, spacing: 6) {
                // User-attached files above the text bubble
                if !message.attachments.isEmpty {
                    UserAttachmentList(attachments: message.attachments, searchMessageId: message.id)
                } else if !message.inputAttachments.isEmpty {
                    // Queued message: show previews from cache before queue drain
                    QueuedAttachmentPreview(attachments: message.inputAttachments)
                }

                // [T-message-footer] 被引用的消息显示成一张引用卡。
                if let quoted = UserMessageMarkers.parse(message.content).quote {
                    UserQuoteCard(quote: quoted)
                }

                if !userDisplayText.isEmpty {
                    HStack(spacing: 6) {
                        SearchHighlightText(userDisplayText, key: searchKey())
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .font(.system(size: FontSettings.shared.scaledMessage(16.5)))
                            .foregroundStyle(message.isQueued ? ChatColors.secondaryText : ChatColors.primaryText)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .modifier(UserBubbleSurface(isQueued: message.isQueued))

                        if message.isQueued {
                            if let onWithdraw {
                                Button {
                                    onWithdraw()
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    }
                }
                // [T-message-footer] 用户指令底部：时间 + 复制 / 编辑 / 追加。
                if !message.isQueued {
                    MessageActionBar(
                        date: message.timestamp,
                        showsCopy: !userDisplayText.isEmpty,
                        showsFavorite: true,
                        isFavorited: message.isFavorite,
                        showsEdit: onEdit != nil,
                        showsAppend: true,
                        onCopy: { UIPasteboard.general.string = userDisplayText },
                        onFavorite: {
                            NotificationCenter.default.post(name: .chatFavoriteMessageRequested, object: nil,
                                                            userInfo: ["messageId": message.id.uuidString])
                        },
                        onEdit: onEdit,
                        onAppend: {
                            NotificationCenter.default.post(name: .chatAppendMessageRequested, object: nil,
                                                            userInfo: ["messageId": message.id.uuidString])
                        }
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .modifier(MinisOpenURLHandler())
            .contentShape(Rectangle())
            // [T-ios-usermsg-contextmenu-preview-shape] The hit-test shape above
            // stays a full Rectangle (so the whole row is long-pressable), but
            // the context-menu PREVIEW must clip to the bubble's rounded shape —
            // otherwise the lifted preview shows square corners while the bubble
            // is RoundedRectangle(cornerRadius: 18). iOS 16+ lets us specify the
            // preview clip shape independently from the interaction shape.
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18))
            .minisContextMenu {
                Button {
                    UIPasteboard.general.string = message.content
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                if let onEdit {
                    Button {
                        onEdit()
                    } label: {
                        Label("Edit", systemImage: "square.and.pencil")
                    }
                }
                if let onRetry {
                    Button {
                        onRetry()
                    } label: {
                        Label("Retry", systemImage: "arrow.counterclockwise")
                    }
                }
                // [T-multi-select-share] Copy / Edit / Retry, a divider, then Share
                // Chat… on its own; the destructive items stay last.
                if let onShareMessages {
                    Divider()
                    Button {
                        onShareMessages()
                    } label: {
                        Label(AppLocalized("Share Chat…"), systemImage: "square.and.arrow.up")
                    }
                }
                // [T-in-chat-search]
                if let open = searchHighlights?.openSearch {
                    if onShareMessages == nil { Divider() }
                    Button {
                        open(nil)
                    } label: {
                        Label(AppLocalized("Search in Chat"), systemImage: "magnifyingglass")
                    }
                }
                if onDeleteFrom != nil || onCompact != nil {
                    Divider()
                }
                if onDeleteFrom != nil {
                    Button(role: .destructive) {
                        showDeleteFromConfirm = true
                    } label: {
                        Label("Delete From Here", systemImage: "trash")
                    }
                }
                if let onCompact {
                    Button(role: .destructive) {
                        onCompact()
                    } label: {
                        Label("Compact Above", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                }
            } preview: {
                // [T-ios-longpress-menu-preview-background] Opaque card so the
                // long-press preview isn't transparent (see MessageContextMenuPreview).
                MessageContextMenuPreview(text: message.content)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        // [T-ios-delete-from-message] Suffix deletion is irreversible and takes
        // the following replies with it, so it gets an explicit confirmation
        // rather than firing straight off the menu.
        .alert(AppLocalized("Delete Message?"), isPresented: $showDeleteFromConfirm) {
            Button(AppLocalized("Cancel"), role: .cancel) {}
            Button(AppLocalized("Delete"), role: .destructive) {
                onDeleteFrom?()
            }
        } message: {
            Text("This message and all messages after it will be deleted. This cannot be undone.")
        }
    }

    // MARK: Assistant Row

    private var assistantRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Assistant label
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color(red: 0.72, green: 0.69, blue: 0.59),
                                     Color(red: 0.6, green: 0.6, blue: 0.55)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                AssistantSoulName()
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ChatColors.primaryText)
            }
            .padding(.top, 4)

            ForEach(message.blocks) { block in
                AssistantBlockView(
                    block: block,
                    message: message,
                    isActiveMessage: isActiveMessage,
                    commandStartTime: commandStartTime,
                    onStop: onStop,
                    onTapBlank: message.usage != nil ? { windowPoint in
                        // Only respond to taps in the bottom 100pt of the message row
                        let bottomZoneTop = rowFrameInWindow.maxY - 100
                        let inZone = windowPoint.y >= bottomZoneTop
                        usageTapLogger.debug("[usageTap] windowPt=\(String(format: "%.0f,%.0f", windowPoint.x, windowPoint.y)) rowBottom=\(String(format: "%.0f", rowFrameInWindow.maxY)) zoneTop=\(String(format: "%.0f", bottomZoneTop)) inZone=\(inZone) showUsage=\(showUsage)")
                        guard inZone else { return }

                        if showUsage {
                            withAnimation(.easeInOut(duration: 0.15)) { usageContentVisible = false }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                showUsage = false
                            }
                        } else {
                            showUsage = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                withAnimation(.easeInOut(duration: 0.2)) { usageContentVisible = true }
                            }
                        }
                    } : nil,
                    onShareMessages: onShareMessages,
                    browserPool: browserPool,
                    toolSnapshots: toolSnapshots,
                    highlightedBlockId: $highlightedBlockId,
                    detailBlock: $detailBlock
                )
            }

            // Typing indicator — "request out, nothing back yet", evaluated per
            // ROUND. See `ChatMessage.shouldShowTypingIndicator`.
            if isActiveMessage && message.shouldShowTypingIndicator {
                TypingIndicator()
            }

            // Inline error + retry
            if let error = message.error {
                inlineError(error)
            }

            // Resume banner for interrupted sessions
            if canResume && message.error == nil {
                resumeBanner
            }

            // Token usage — two-phase reveal: space expands first, then content fades in
            // [T-retry-log-sheet] The "↻ N" interrupt badge is gone (in step
            // with BridgedAssistantFooterV3): retries show as a marker in the
            // typing row, only while one is under way.
            if showUsage {
                HStack(spacing: 6) {
                    if let usage = message.usage {
                        usageCapsule(usage)
                            .opacity(usageContentVisible ? 1 : 0)
                    }
                    Spacer()
                    // [T-usage-capsule-time] Right-aligned, outside the
                    // capsule. Kept byte-for-byte in step with the SAME row in
                    // BridgedAssistantFooterV3 (CollectionViewMessageListV3),
                    // which is the copy an ASSISTANT reply actually renders —
                    // this one only ever draws user / compactDivider /
                    // systemInfo rows. Editing one without the other is how
                    // the clock shipped twice without ever being on screen.
                    if showUsage, let completedAt = message.completedAt {
                        Text(Self.completedAtFormatter.string(from: completedAt))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(ChatColors.tertiaryText)
                            .opacity(usageContentVisible ? 1 : 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        // [T-ios-geometry-observer-crash] THE crasher from the v1.8b13 IPS:
        // onChange(of: geo.frame(in: .global)) wrote state inside the
        // geometry-observer path and tripped the async renderer
        // (ViewGraphGeometryObservers.needsUpdate SIGTRAP). onGeometryChange
        // measures the same row bounds the background GeometryReader did,
        // and its initial fire covers the old onAppear seed.
        .minisOnGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { rowFrameInWindow = $0 }
        .background {
            // Context menu on the background layer so it only fires on
            // blank areas — UITextView link taps in the foreground take priority.
            Color.clear
                .contentShape(Rectangle())
                .minisContextMenu {
                    // [T-ios-msg-contextmenu-recursion-crash] Gate the eager menu
                    // tree behind an Equatable key so the cell body churn during
                    // `gh`/shell streaming output doesn't rebuild + re-diff the
                    // whole menu subtree every frame — the deep ContextMenuModifier
                    // / UnwrapConditional recursion that blew the update stack into
                    // unmapped heap (incident 98E8805F). Copy actions read
                    // `fullReplyText` lazily at TAP time, so the menu structure
                    // only needs rebuilding when the key changes: which optional
                    // actions exist + the streaming-disabled state.
                    EquatableMenuGate(key: AssistantMenuKey(
                        messageId: message.id,
                        hasReadAloud: onReadAloud != nil,
                        hasShareMessages: onShareMessages != nil,
                        hasCompact: onCompact != nil,
                        isActive: isActiveMessage,
                        hasSearchInChat: searchHighlights?.openSearch != nil
                    )) {
                        Button {
                            UIPasteboard.general.string = fullReplyText
                        } label: {
                            Label("Copy All", systemImage: "doc.on.doc")
                        }
                        Button {
                            UIPasteboard.general.string = fullReplyText
                        } label: {
                            Label(AppLocalized("Copy as Markdown"), systemImage: "text.quote")
                        }
                        if let onReadAloud {
                            Button {
                                onReadAloud()
                            } label: {
                                Label(AppLocalized("Read from Start"), systemImage: "play.circle")
                            }
                            // Greyed out while streaming so it can't clash with the
                            // live streaming TTS of the same reply.
                            .disabled(isActiveMessage)
                        }
                        if let onShareMessages {
                            Button {
                                onShareMessages()
                            } label: {
                                Label(AppLocalized("Share Chat…"), systemImage: "square.and.arrow.up")
                            }
                        }
                        // [T-in-chat-search]
                        if let open = searchHighlights?.openSearch {
                            Button {
                                open(nil)
                            } label: {
                                Label(AppLocalized("Search in Chat"), systemImage: "magnifyingglass")
                            }
                        }
                        if let onCompact {
                            Divider()
                            Button(role: .destructive) {
                                onCompact()
                            } label: {
                                Label("Compact Above", systemImage: "arrow.down.right.and.arrow.up.left")
                            }
                        }
                    }
                    .equatable()
                } preview: {
                    // [T-ios-longpress-menu-preview-background] Opaque card for
                    // this Color.clear-attached contextMenu (see
                    // MessageContextMenuPreview).
                    MessageContextMenuPreview(text: fullReplyText)
                }
        }
        .sheet(item: $detailBlock) { block in
            // [T-agent-tool-sheet-unified] The agent block takes the same
            // live sheet as every other tool.
            ToolLiveSheet(toolBlocks: message.blocks.filter { $0.toolStatus != nil },
                          initialIdx: message.blocks.filter({ $0.toolStatus != nil }).firstIndex(where: { $0.id == block.id }) ?? 0,
                          toolSnapshots: toolSnapshots, browserPool: browserPool)
        }
    }

    /// [T-usage-capsule-time] 24-hour HH:mm for the capsule's completion clock.
    ///
    /// `en_US_POSIX` is not cosmetic: a bare `dateFormat = "HH:mm"` is still
    /// resolved against the device locale, and a region on a 12-hour clock
    /// renders it as 12-hour — so on those devices "22:30" would come out
    /// "10:30" with no AM/PM to tell them apart. Pinning the locale is what
    /// makes 24-hour actually mean 24-hour.
    ///
    /// Static because a DateFormatter is expensive to build and this runs per
    /// message per render pass.
    private static let completedAtFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    @ViewBuilder
    private func usageCapsule(_ usage: TokenUsage) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "speedometer")
                .font(.system(size: 9))
            Text(usageSummary(usage))
                .font(.system(size: 10, design: .monospaced))
        }
        .foregroundStyle(ChatColors.tertiaryText)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(ChatColors.userBubble.opacity(0.6))
        .clipShape(Capsule())
        .transition(.opacity.combined(with: .scale(scale: 0.8)))
    }

    private func usageSummary(_ u: TokenUsage) -> String {
        var parts: [String] = []
        if u.latestContextTokens > 0 {
            parts.append("ctx:\(formatTokenCount(u.latestContextTokens))")
        }
        parts.append("in:\(formatTokenCount(u.inputTokens))")
        parts.append("out:\(formatTokenCount(u.outputTokens))")
        if u.cacheReadTokens > 0 {
            parts.append("cache:\(formatTokenCount(u.cacheReadTokens))")
        }
        if u.cacheCreationTokens > 0 {
            parts.append("+cache:\(formatTokenCount(u.cacheCreationTokens))")
        }
        return parts.joined(separator: " ")
    }

    /// [T-ios-context-usage-hint] Shared with the composer usage line; see
    /// TokenCountFormatter.
    private func formatTokenCount(_ count: Int) -> String {
        TokenCountFormatter.short(count)
    }

    @ViewBuilder
    private func inlineError(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                // [T-error-detail-visible issue #368] Was lineLimit(2), which
                // could not show the reason at all: a group failure composes one
                // "⚠️ <model> (<instance>): <reason>" line per attempted entry and
                // appends the real upstream description LAST
                // (groupExhaustedError, AIChatViewModel+Fallback.swift). Two lines
                // were spent on trail lines, so an upstream 400 such as
                // "reasoning_text … must be passed back" was always clipped —
                // measured on-simulator at 280pt and 340pt, where even a
                // single-entry trail cut the sentence mid-phrase.
                //
                // Keep a bounded preview; the action below opens the entire
                // error in a selectable, scrollable sheet without growing this
                // collection-view cell or leaving its height cache stale.
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button {
                    UIPasteboard.general.string = error
                } label: {
                    Label(AppLocalized("Copy Error"), systemImage: "doc.on.doc")
                }
            }

            HStack(spacing: 8) {
                ChatErrorDetailsButton(error: error)
                Spacer()

                if autoRetryAttempt > 0 {
                    Text("Retry in \(autoRetryCountdown)s (\(autoRetryAttempt)/\(AIChatViewModel.retryDelays.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(Capsule())
                } else if let onRetry {
                    Button(action: onRetry) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                            Text("Retry")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(ChatColors.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(ChatColors.primaryText.opacity(0.15))
                        .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var resumeBanner: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "pause.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text("Interrupted — tap Resume to continue")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let onResume {
                Button(action: onResume) {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.semibold))
                        Text("Resume")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.orange)
                    .clipShape(Capsule())
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // [T-ios-typing-indicator-scope] The local `hasVisibleContent` that used to
    // live here is gone: the typing indicator's predicate now has exactly one
    // definition, `ChatMessage.shouldShowTypingIndicator`. Keeping a private
    // copy per view is what let the four call sites drift apart in the first
    // place.
}




// MARK: - [T-message-footer] 消息底部操作栏

/// 每条消息底部的操作栏：时间 + 操作按钮。
/// 显示哪些按钮、点了做什么都由调用方决定，和长按菜单共用同一批动作。
struct MessageActionBar: View {
    let date: Date
    var showsSpeak = false
    var showsCopy = false
    var showsQuote = false
    var showsRetry = false
    var showsShare = false
    var showsFavorite = false
    var isFavorited = false
    var showsEdit = false
    var showsAppend = false
    var onSpeak: (() -> Void)?
    var onCopy: (() -> Void)?
    var onQuote: (() -> Void)?
    var onRetry: (() -> Void)?
    var onShare: (() -> Void)?
    var onFavorite: (() -> Void)?
    var onEdit: (() -> Void)?
    var onAppend: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Text(MessageTimestamp.string(for: date))
                .font(.system(size: 10.5))
                .foregroundStyle(ChatColors.tertiaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 8)
            if showsSpeak, let onSpeak { iconButton("speaker.wave.2", "朗读", onSpeak) }
            if showsCopy, let onCopy { iconButton("doc.on.doc", "复制", onCopy) }
            if showsQuote, let onQuote { iconButton("quote.bubble", "引用", onQuote) }
            if showsFavorite, let onFavorite {
                iconButton(isFavorited ? "star.fill" : "star", isFavorited ? "取消收藏" : "收藏", onFavorite)
            }
            if showsRetry, let onRetry { iconButton("arrow.clockwise", "重新生成", onRetry) }
            if showsShare, let onShare { iconButton("square.and.arrow.up", "分享", onShare) }
            if showsEdit, let onEdit { iconButton("pencil", "编辑", onEdit) }
            if showsAppend, let onAppend { iconButton("plus.bubble", "追加", onAppend) }
        }
        .padding(.top, 1)
    }

    private func iconButton(_ symbol: String, _ title: String,
                            _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ChatColors.secondaryText)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}


/// [T-message-footer] 用户消息上方显示的被引用片段。
struct UserQuoteCard: View {
    let quote: MessageQuote

    /// [T-message-footer] 点引用卡跳回被引用的那条消息（还在列表里时）。
    private func jumpToOriginal() {
        guard !quote.messageId.isEmpty else { return }
        NotificationCenter.default.post(name: .scrollToMessageRequested, object: nil,
                                        userInfo: ["messageId": quote.messageId])
    }

    var body: some View {
        Button(action: jumpToOriginal) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ChatColors.secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text("引用 · \(quote.roleLabel)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ChatColors.secondaryText)
                    Text(quote.snippet)
                        .font(.system(size: 12))
                        .foregroundStyle(ChatColors.secondaryText)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: 260, alignment: .leading)
            .background(ChatColors.secondaryText.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(quote.messageId.isEmpty)
    }
}


// MARK: - [T-favorite] 收藏列表面板

/// 收藏的消息列表：点一条 → 切到对应会话并跳回那条消息。
/// 左滑可以加自定义备注或删除（删除要二次确认）。
struct FavoritesListView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var items: [FavoriteMessageItem] = []
    @State private var loaded = false
    @State private var pendingDelete: FavoriteMessageItem?
    @State private var noteTarget: FavoriteMessageItem?
    @State private var noteDraft = ""

    var body: some View {
        MinisNavigationStack {
            Group {
                if !loaded {
                    ProgressView()
                } else if items.isEmpty {
                    Text("还没有收藏的消息")
                        .font(.system(size: 14))
                        .foregroundStyle(ChatColors.secondaryText)
                } else {
                    List {
                        ForEach(items) { item in
                            Button { open(item) } label: { row(item) }
                                .buttonStyle(.plain)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        pendingDelete = item
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    Button {
                                        noteTarget = item
                                        noteDraft = item.note ?? ""
                                    } label: {
                                        Label("备注", systemImage: "square.and.pencil")
                                    }
                                    .tint(.blue)
                                }
                        }
                    }
                }
            }
            .navigationTitle("收藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            // 备注编辑
            .alert("自定义备注", isPresented: Binding(
                get: { noteTarget != nil },
                set: { if !$0 { noteTarget = nil } }
            )) {
                TextField("备注", text: $noteDraft)
                Button("保存") { saveNote() }
                Button("清除备注", role: .destructive) { clearNote() }
                Button("取消", role: .cancel) { noteTarget = nil }
            } message: {
                Text("清除备注后恢复显示默认内容。")
            }
            // 删除二次确认
            .alert("删除这条收藏？", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )) {
                Button("取消", role: .cancel) { pendingDelete = nil }
                Button("删除", role: .destructive) { confirmDelete() }
            } message: {
                Text("删除后这条消息不再出现在收藏列表里。")
            }
        }
        .task {
            items = await ChatStore.shared.favoriteMessages()
            loaded = true
        }
    }

    @ViewBuilder
    private func row(_ item: FavoriteMessageItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: item.role == "user" ? "person.fill" : "sparkles")
                    .font(.system(size: 11))
                    .foregroundStyle(ChatColors.secondaryText)
                Text(item.role == "user" ? "用户" : "助手")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ChatColors.secondaryText)
                if item.note?.isEmpty == false {
                    Image(systemName: "pencil")
                        .font(.system(size: 9))
                        .foregroundStyle(ChatColors.tertiaryText)
                }
                Spacer()
                Text(MessageTimestamp.string(for: item.createdAt))
                    .font(.system(size: 10.5))
                    .foregroundStyle(ChatColors.tertiaryText)
            }
            if let note = item.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ChatColors.primaryText)
                    .lineLimit(2)
                Text(item.snippet)
                    .font(.system(size: 12))
                    .foregroundStyle(ChatColors.tertiaryText)
                    .lineLimit(1)
            } else {
                Text(item.snippet)
                    .font(.system(size: 13))
                    .foregroundStyle(ChatColors.primaryText)
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 2)
    }

    private func saveNote() {
        guard let target = noteTarget else { return }
        let trimmed = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        noteTarget = nil
        Task {
            await ChatStore.shared.setFavoriteNote(target.messageId, note: trimmed)
            items = await ChatStore.shared.favoriteMessages()
        }
    }

    private func clearNote() {
        guard let target = noteTarget else { return }
        noteTarget = nil
        Task {
            await ChatStore.shared.setFavoriteNote(target.messageId, note: nil)
            items = await ChatStore.shared.favoriteMessages()
        }
    }

    private func confirmDelete() {
        guard let target = pendingDelete else { return }
        pendingDelete = nil
        Task {
            await ChatStore.shared.setMessageFavorite(target.messageId, sessionId: target.sessionId,
                                                      role: target.role, snippet: target.snippet,
                                                      favorite: false)
            items = await ChatStore.shared.favoriteMessages()
        }
    }

    private func open(_ item: FavoriteMessageItem) {
        dismiss()
        guard let sid = item.sessionId else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            NotificationCenter.default.post(name: .openSessionFromIntent, object: nil,
                                            userInfo: ["sessionId": sid])
            // 等会话加载完再滚动到那条消息。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                NotificationCenter.default.post(name: .scrollToMessageRequested, object: nil,
                                                userInfo: ["messageId": item.messageId])
            }
        }
    }
}
