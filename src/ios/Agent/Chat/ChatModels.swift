import Combine
import Foundation
import SwiftUI
import UIKit

// MARK: - Models

/// Structured metadata for a user-attached file (image, document, etc.).
struct AttachmentMeta: Identifiable, Equatable {
    let id = UUID()
    /// Linux path, e.g. `/var/minis/attachments/uploads/photo.jpg`
    let path: String
    let size: Int
    let modified: Date
    /// Card label override for files whose on-disk name is an opaque UUID
    /// (pasted-text refs). `path` must keep the REAL name — the minis://
    /// resolver looks files up by it — so the human-readable name travels
    /// separately. nil = show the path's last component as before.
    var displayName: String? = nil
    /// [T-paste-live-bubble-card] Set only for pasted-text refs: the
    /// `[Pasted#N]` id and the pasted character count. Drives the composer-
    /// chip-style tile ("#N · n chars") instead of the generic file tile —
    /// a paste is a content reference, not a user file, and must not read
    /// like one.
    var pastedId: Int? = nil
    var pastedCharCount: Int? = nil

    /// Derive a `minis://` URL from the Linux path.
    var minisURL: String {
        guard path.hasPrefix("/var/minis/") else { return path }
        let rel = String(path.dropFirst("/var/minis/".count))
        return "minis://\(rel)"
    }

    var fileName: String {
        displayName ?? (path as NSString).lastPathComponent
    }

    var isImage: Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "gif", "webp", "heic"].contains(ext)
    }

    var isVideo: Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["mp4", "mov", "m4v", "avi", "mkv"].contains(ext)
    }
}

final class ChatMessage: Identifiable, ObservableObject {
    let id = UUID()
    let role: ChatMessageRole
    @Published var content: String
    /// For assistant turns: ordered list of content blocks (text + tool calls)
    @Published var blocks: [AssistantBlock] = []
    /// Error that terminated this assistant turn (nil = no error).
    @Published var error: String?
    /// Number of mid-stream auto-retries that completed successfully before this turn finished.
    /// Shown as a small badge in the UI. Reset to 0 when the user manually retries.
    @Published var streamInterruptCount: Int = 0
    /// Accumulated token usage for this assistant turn.
    @Published var usage: TokenUsage?
    /// Structured metadata for user-attached files (images & documents).
    @Published var attachments: [AttachmentMeta] = []
    /// Raw input attachments for preview before queue drain (cache URLs still valid).
    @Published var inputAttachments: [InputAttachment] = []
    /// True when all tool calls have completed and we're waiting for the model's next response.
    @Published var isAwaitingModelResponse = false
    /// True when this message is queued but not yet injected into the agent loop.
    @Published var isQueued = false
    /// True if this message is from the compacted history zone (read-only, no actions).
    @Published var isCompactedHistory = false
    /// True when this compact divider is still loading (LLM generating summary).
    @Published var isCompactLoading = false
    /// SF Symbol name for systemInfo rows (e.g. "brain.head.profile", "arrow.down.right.and.arrow.up.left").
    var systemIcon: String?
    /// LLM-generated compact summary (for display in info sheet on compact divider).
    var compactSummary: String?
    /// sort_order of the FIRST raw message that contributed to this UI message.
    /// Used by Phase 2.5 to locate the compact divider position on reload.
    var sourceSortOrder: Int?
    /// sort_order of the LAST raw message folded into this UI message. For an
    /// assistant turn that was streamed across multiple raw rows (continuation
    /// blocks appended via the `continuation` path in Phase 2), this differs
    /// from `sourceSortOrder`. compactMarker resolution uses the inclusive
    /// range [sourceSortOrder ... lastSourceSortOrder] when matching a raw
    /// row's sortOrder back to its UI message — without this, an anchor that
    /// landed on a continuation row would fail to resolve and the divider
    /// would slide to the top of the list.
    var lastSourceSortOrder: Int?
    /// Links back to the QueuedPrompt so we can withdraw it.
    var queuedPromptId: UUID?
    /// UI only. The assistant keeps appending to one message while callbacks
    /// wait in the queue. Keep the arrival boundary, not a mutable array index.
    var liveCallbackAnchor: (message: UUID, after: UUID?)?
    /// [T-edit-anchor-link] `AgentMessage.anchorId` of the agentHistory entry
    /// this user bubble became. Several bubbles share one id when a queue drain
    /// merged them into one entry. In memory only. nil = not linked (yet).
    var historyAnchorId: UUID?
    /// [T-edit-anchor-link] True from send()'s bubble append until its
    /// agentHistory entry lands. send() appends the entry only after several
    /// awaits, so a Stop + Edit can reach this bubble before it has one.
    var awaitingHistoryEntry = false
    let timestamp = Date()
    /// [T-usage-capsule-time] When this turn FINISHED, for the clock on the
    /// usage capsule.
    ///
    /// Deliberately not `timestamp`: that is a property initializer, so it
    /// fires when the bubble is constructed — for an assistant turn, before a
    /// single token has streamed. On a long turn the two are minutes apart,
    /// and the capsule reports completion, so it needs the later one.
    ///
    /// Set alongside `usage` on the live path (the same moment the turn is
    /// declared finished) and restored from the persisted row's `createdAt` on
    /// reload — that column is stamped in `buildRawMessage`, which runs at
    /// persist time, i.e. after the turn ended. nil for a turn still running,
    /// and for an old row whose usage was never recorded.
    ///
    /// `@Published` to match `usage`, the field it is written with. Without it
    /// a live turn sets the clock but publishes nothing, so the capsule that is
    /// already on screen keeps its pre-completion render until some other
    /// change happens to repaint it.
    @Published var completedAt: Date?
    /// [T-favorite] 这条消息是否已收藏（界面显示星标状态）。
    @Published var isFavorite: Bool = false

    init(role: ChatMessageRole, content: String, blocks: [AssistantBlock] = [], isQueued: Bool = false) {
        self.role = role
        self.content = content
        self.blocks = blocks
        self.isQueued = isQueued
    }

    /// [T-bridge-message-ui-leak] True when this UI message is the internal
    /// role-alternation bridge (#579) that must never render as a chat bubble.
    /// The bridge is filtered out of the DB-reload path (loadSession), but a
    /// leak through any OTHER path that pushes into `messages` (e.g. a rebuild
    /// that bypasses that loop) surfaced it in the chat. Filtering at the single
    /// UI collection sink (applySnapshot) using this property catches every
    /// path uniformly. Checks both `content` and a lone text block, since a
    /// leaked bridge may arrive in either shape. Uses the shared bridge-text
    /// set so old- and new-wording bridges are both caught.
    /// [T-p3-agent-callback-cell] A user-role message that is really an
    /// agent reporting back (`<agent_callback …>`); rendered as a callback
    /// cell, not a user bubble. Parsed on demand — the prefix test rejects
    /// ordinary messages in O(1).
    var agentCallback: AgentCallback? {
        guard role == .user, AgentCallback.isCallbackText(content) else { return nil }
        return AgentCallback.parse(content)
    }

    /// [T-sub-agents-turn-anchor] A turn the USER actually started, and can
    /// still see — what "jump to the previous turn" should land on.
    ///
    /// Not every `.user` message is one. A sub agent's completion and progress
    /// reports are injected as user-role messages (every provider accepts
    /// those) and render as their own callback card, not as a bubble the user
    /// typed; a queued message has not been sent yet; compacted history is a
    /// placeholder standing in for messages that are no longer displayed.
    /// Counting any of them as a turn makes the button appear to do nothing —
    /// it scrolls to something the user does not recognise as the start of a
    /// turn, or to a row that is not rendered at all.
    var isUserTurnAnchor: Bool {
        role == .user && agentCallback == nil && !isQueued && !isCompactedHistory
    }

    var isInternalBridge: Bool {
        guard role == .assistant else { return false }
        if RawMessage.isInternalBridgeText(content) { return true }
        // A bridge carried as a single text block with no other content.
        if content.isEmpty, blocks.count == 1,
           case .text = blocks[0].kind,
           RawMessage.isInternalBridgeText(blocks[0].content) {
            return true
        }
        return false
    }

    /// [T-ios-typing-indicator-scope] Whether the typing indicator should be
    /// drawn for this message, given it is the active (last, still-processing)
    /// one. The single source of truth — the footer's render branch, its
    /// `hasFooterContent` collapse test, the layout height seed, and the legacy
    /// list view must all ask THIS, or they drift apart and the footer reserves
    /// height for a row nobody draws (the "blank strip" bug).
    ///
    /// The indicator means "the request is out and nothing has come back yet".
    /// That is a per-ROUND question, not a per-message one: inside an agent
    /// loop, every tool round issues a fresh request, and the wait before its
    /// first token deserves the same feedback as the very first wait. So:
    ///
    ///   * `blocks.isEmpty` — the opening wait, before any content exists.
    ///   * `isAwaitingModelResponse && !hasRunningTool` — the wait between
    ///     rounds. The view model sets `isAwaitingModelResponse` after each
    ///     tool round completes and clears it on the next `contentBlockStart`
    ///     (AIChatViewModel+SSEStream), so it brackets exactly the dead air.
    ///
    /// The `!hasRunningTool` half is what keeps this from regressing to the
    /// original bug: while a tool is actually executing, its card is on screen
    /// animating its own running state, and stacking a second "thinking…" row
    /// under it was pure redundancy that reserved ~48pt of visually blank space.
    /// Earlier blocks from previous rounds deliberately do NOT suppress the
    /// indicator — content produced two rounds ago says nothing about whether
    /// THIS round has started producing.
    var shouldShowTypingIndicator: Bool {
        if blocks.isEmpty { return true }
        guard isAwaitingModelResponse else { return false }
        return !blocks.contains { block in
            switch block.toolStatus {
            case .streaming, .running: return true
            default: return false
            }
        }
    }
}

/// A user prompt queued while the agent is processing.
struct QueuedPrompt: Identifiable {
    let id = UUID()
    let text: String
    let attachments: [InputAttachment]
    let timestamp = Date()
    /// [T-paste-live-bubble-card] Pre-planned media file ids (paste id →
    /// storage uuid) chosen at ENQUEUE time so the queued bubble is born
    /// with its paste cards; the drain's consumePastedDraft writes to these
    /// exact ids, keeping the birth-time card paths valid.
    var pastePlan: [Int: String] = [:]
    /// [T-p2-gentle-job-injection] True for prompts injected by a background
    /// job (helper completion, minis-scheduled fire). A user's own follow-up
    /// interrupts the running plan at the next tool boundary; a job result is
    /// not urgent and must wait until the loop has fully converged.
    var deferUntilIdle: Bool = false
    /// [T-queued-callback-reminder] True once the running loop has told the
    /// model this queued sub-agent result exists (QueuedCallbackReminder).
    /// In memory only; a queued prompt is listed in at most one reminder.
    var reminderSent: Bool = false
    /// Display only. Reuse the enqueue-time parse rather than parsing long
    /// result bodies on every status-strip update. Never controls delivery.
    var subagentReport: (kind: AgentCallback.Kind, jobID: String)? = nil
}

/// Token usage for the current assistant turn.
/// `inputTokens` and `outputTokens` track the **peak** values seen across all
/// SSE chunks and API calls in the turn — using max() rather than summation so
/// that providers emitting cumulative usage on every chunk don't inflate the count.
/// Cache metrics and context size reflect only the **latest** API call, since
/// cumulative cache numbers are misleading in multi-call agent turns.
// MARK: - Context usage [T-ios-context-usage-hint]

/// How much of the active model's context window the conversation occupies,
/// taken from the most recent assistant turn that reported usage.
///
/// `usedTokens` is `TokenUsage.latestContextTokens` — the input size of the
/// LAST API call (prompt + cache read + cache creation), which is the true
/// "what the model sees next turn" figure. `windowTokens` is
/// `AIChatViewModel.effectiveContextWindow` (group override, else the model's
/// own window). Both are required to be > 0: a provider that never reports
/// usage yields no `ContextUsage` at all, so nothing downstream can render a
/// misleading "0%".
struct ContextUsage: Equatable {
    static let warningFraction: Double = 0.7
    static let criticalFraction: Double = 0.8

    let usedTokens: Int
    let windowTokens: Int

    var fraction: Double {
        windowTokens > 0 ? Double(usedTokens) / Double(windowTokens) : 0
    }
    var percent: Int { Int((fraction * 100).rounded()) }

    enum Tier: Equatable {
        /// Below 70%: no highlight, no glow.
        case normal
        /// 70–80%: orange numbers, amber glow.
        case warning
        /// 80%+: red numbers, red glow.
        case critical
    }
    var tier: Tier {
        if fraction >= Self.criticalFraction { return .critical }
        if fraction >= Self.warningFraction { return .warning }
        return .normal
    }
}

/// One request to show the usage line in the composer placeholder after a
/// turn. `generation` is what makes it a request rather than a value: the
/// Coordinator acts once per generation, so a re-render carrying the same
/// hint is a no-op and a newer generation supersedes a pending one.
///
/// `highlights` are the exact substrings the number segments were formatted
/// as, so the label can locate them with `range(of:)` regardless of the
/// locale's word order — no regex over the localized sentence.
struct ContextUsageHint: Equatable {
    let generation: Int
    let text: String
    let highlights: [String]
    let tier: ContextUsage.Tier
    /// [T-quota-composer-hint] The quota figure inside `text`, if a quota
    /// segment was appended; tinted by `quotaTier`, independently of the
    /// context tier (a nearly full context says nothing about the balance).
    var quotaHighlight: String? = nil
    var quotaTier: ContextUsage.Tier = .normal
    /// [T-composer-hint-carousel] What the composer placeholder shows in turn,
    /// one line each, every 2 s: the context figures, then the quota (when
    /// known). `text` stays the whole line for the voice panel and the logs.
    var pages: [Page] = []

    /// One placeholder line and the figures in it to tint.
    struct Page: Equatable {
        let text: String
        let highlights: [String]
        let tier: ContextUsage.Tier
    }

    /// [T-quota-composer-hint] The current model's quota, already worded
    /// ("Balance CN¥36.51"), appended after the context figures.
    struct QuotaPart: Equatable {
        let text: String
        let highlight: String
        let tier: ContextUsage.Tier
    }

    static func make(usage: ContextUsage, generation: Int, quota: QuotaPart? = nil) -> ContextUsageHint {
        let pct = "\(usage.percent)%"
        // [T-composer-hint-carousel] Context and quota are separate lines that
        // take turns, so each has a whole line to itself: the "used" wording
        // and the spaces around the slash that T-composer-hint-compact
        // dropped to squeeze both into one line are back.
        let size = "\(TokenCountFormatter.short(usage.usedTokens)) / \(TokenCountFormatter.short(usage.windowTokens))"
        // Interpolations extract as `%@`, so the key is "Context %@ used · %@"
        // — one translatable entry, and translations may reorder with
        // `%1$@` / `%2$@`.
        let contextText = AppLocalized("Context \(pct) used · \(size)")
        var pages = [Page(text: contextText, highlights: [pct, size], tier: usage.tier)]
        var text = contextText
        if let quota {
            text += " · " + quota.text
            pages.append(Page(text: quota.text, highlights: [quota.highlight], tier: quota.tier))
        }
        return ContextUsageHint(generation: generation, text: text, highlights: [pct, size], tier: usage.tier,
                                quotaHighlight: quota?.highlight, quotaTier: quota?.tier ?? .normal,
                                pages: pages)
    }
}

extension ContextUsage.Tier {
    /// Ordering for "crossed upward" comparisons: normal < warning < critical.
    var rank: Int {
        switch self {
        case .normal: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }
}

/// [T-ios-context-usage-realtime-crossing] Decides whether a usage update is a
/// "first crossing" worth an immediate hint while a turn is still running.
///
/// The window is not monotonic — a model switch changes the denominator, a
/// compaction shrinks the numerator — so the tier can rise, fall and rise
/// again within one session. Every observation updates `lastTier`; only an
/// observation whose tier is strictly higher than the previous one is a
/// crossing, and a crossing is rate-limited to one per `minInterval` so a
/// value flapping across a threshold (69% → 71% → 69% → 71%) cannot flash the
/// composer. The loop-end hint shares this record: `recentlyFired` lets it
/// skip a duplicate line for a tier the mid-loop path just announced.
struct ContextTierCrossingTracker: Equatable {
    static let minInterval: TimeInterval = 4.0

    private(set) var lastTier: ContextUsage.Tier = .normal
    private(set) var lastFiredAt: Date? = nil
    private(set) var lastFiredTier: ContextUsage.Tier? = nil

    /// Session load / switch: adopt the loaded tier without treating it as a
    /// crossing, and forget any rate-limit state from the previous session.
    mutating func reset(to tier: ContextUsage.Tier) {
        lastTier = tier
        lastFiredAt = nil
        lastFiredTier = nil
    }

    /// Records the observation and returns true when it is an upward crossing
    /// that is not rate-limited. Does NOT mark a firing — the caller decides
    /// whether a hint is actually shown (composer empty, user turn, ...) and
    /// then calls `markFired`.
    mutating func observe(_ tier: ContextUsage.Tier, now: Date) -> Bool {
        let previous = lastTier
        lastTier = tier
        guard tier.rank > previous.rank else { return false }
        // Rate limit only re-announcing a tier at or below the last one shown
        // (threshold flapping); a genuine rise past a HIGHER line is never
        // held back by the interval.
        if let firedAt = lastFiredAt, now.timeIntervalSince(firedAt) < Self.minInterval,
           tier.rank <= (lastFiredTier?.rank ?? -1) { return false }
        return true
    }

    mutating func markFired(_ tier: ContextUsage.Tier, now: Date) {
        lastFiredAt = now
        lastFiredTier = tier
    }

    /// True when a hint for this same tier fired less than `minInterval` ago.
    func recentlyFired(for tier: ContextUsage.Tier, now: Date) -> Bool {
        guard let firedAt = lastFiredAt, lastFiredTier == tier else { return false }
        return now.timeIntervalSince(firedAt) < Self.minInterval
    }
}

/// Short token counts ("850", "1.2k", "124k") — the one formatter shared by
/// the message-footer usage capsule and the composer usage line, so the two
/// can never disagree on rounding.
enum TokenCountFormatter {
    static func short(_ count: Int) -> String {
        if count >= 1000 {
            let k = Double(count) / 1000.0
            return k.truncatingRemainder(dividingBy: 1) == 0
                ? "\(Int(k))k"
                : String(format: "%.1fk", k)
        }
        return "\(count)"
    }
}

struct TokenUsage {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheCreationTokens: Int = 0
    var cacheReadTokens: Int = 0
    /// Context size of the latest API call (input + cache_read + cache_creation).
    var latestContextTokens: Int = 0
    /// [T-ctx-measure-outbound] Our estimate of that same request (history +
    /// system prompt + tools), and the system-prompt-plus-tools share of it.
    /// Stored next to `latestContextTokens` because only the PAIR is useful:
    /// their ratio calibrates `ContextSizeMeter` for this session, and since
    /// both describe one request the ratio stays valid across compaction,
    /// revert and relaunch — unlike the raw report, which goes stale the
    /// moment the history changes. 0 = not recorded (older rows, or a provider
    /// that reported no usage).
    var estimatedRequestTokens: Int = 0
    var estimatedFixedTokens: Int = 0
    /// The model that served the request the pair describes. Ratios are kept
    /// per model because they mostly reflect the tokenizer. nil on older rows.
    var calibrationModelId: String? = nil
    /// ContextSizeMeter.estimatorVersion behind `estimatedRequestTokens`; 0 on
    /// rows that predate it (see StoredTokenUsage.estimatorVersion).
    var estimatorVersion: Int = 0

    mutating func add(_ u: LLMUsage) {
        // Use max() instead of += to handle providers that emit cumulative usage
        // on every SSE chunk (e.g. DeepSeek-V4-Flash). With += the final count
        // would be the sum of all intermediate values (0+1+2+...+N ≈ N²/2).
        // max() is correct for both cases:
        //   • Provider sends usage only on the last chunk → same as +=, one update
        //   • Provider sends incremental cumulative usage each chunk → last (max) value wins
        //   • Agent multi-turn (multiple API calls) → each call's input grows, max is correct
        // [GH#384] …but max() alone breaks when a provider reports the cache
        // LATE. Gemini emits usageMetadata on every chunk and only names
        // `cachedContentTokenCount` on the last one, so the earlier chunks
        // legitimately report the whole prompt as fresh input (49016) and the
        // final one reports the remainder (3990). Plain max() would keep 49016
        // while also taking cacheRead=45026, counting the cached tokens twice —
        // the capsule's hit rate is cacheRead / (input + cacheRead), which would
        // read 47.8% instead of the true 91.8%.
        //
        // So when a chunk newly reports a cache, its input supersedes rather
        // than competes: the two numbers describe one split of one prompt and
        // must come from the same chunk. Providers that report the cache from
        // the first chunk (OpenAI, Anthropic) are unaffected — their input never
        // shrinks — and the max() rationale above still governs everything else.
        let cacheNewlyReported = (u.cacheReadInputTokens ?? 0) > cacheReadTokens
        inputTokens = cacheNewlyReported ? u.inputTokens : max(inputTokens, u.inputTokens)
        outputTokens = max(outputTokens, u.outputTokens)
        cacheCreationTokens = (u.cacheCreationInputTokens ?? 0)
        cacheReadTokens = (u.cacheReadInputTokens ?? 0)
        latestContextTokens = u.inputTokens
            + (u.cacheReadInputTokens ?? 0)
            + (u.cacheCreationInputTokens ?? 0)
    }
}

enum ChatMessageRole {
    case user
    case assistant
    /// A visual separator showing where context was compacted.
    case compactDivider
    /// Ephemeral UI-only info message (not sent to LLM, not persisted).
    case systemInfo
}

/// Execution status of a tool block.
enum ToolBlockStatus: Equatable {
    case streaming(bytes: Int)
    case running
    case success
    case failed(message: String)
    case cancelled
}

/// The visible tail is bounded independently of the canonical thinking text.
/// Prepare the live slice on the SSE worker, not on every SwiftUI body pass.
struct ThinkingWindow: Sendable {
    let text: String
    let total: Int
    let shown: Int
    let streaming: Bool

    init(_ content: String, count: Int, streaming: Bool) {
        total = count
        self.streaming = streaming
        let limit = streaming ? 2_000 : 8_000
        guard count > limit else {
            text = content
            shown = count
            return
        }
        // Move the live start in chunks instead of discarding one leading
        // character every tick. TextKit can append until the next rollover.
        let excess = count - limit
        let length = streaming ? limit - (256 - excess % 256) % 256 : limit
        // Only align to a nearby newline. A long paragraph ending in a
        // newline must not erase almost the entire window.
        let tail = content.suffix(length)
        if let newline = tail.prefix(128).firstIndex(of: "\n") {
            let start = tail.index(after: newline)
            text = String(tail[start...])
            shown = length - tail.distance(from: tail.startIndex, to: start)
        } else {
            text = String(tail)
            shown = length
        }
    }

    /// nil = replace the window, empty = no change. UTF-8 rather than
    /// Character offsets keeps a split combining sequence intact.
    func suffixToAppend(after previous: ThinkingWindow) -> String? {
        guard total - shown == previous.total - previous.shown,
              text.utf8.starts(with: previous.text.utf8) else { return nil }
        return String(decoding: text.utf8.dropFirst(previous.text.utf8.count), as: UTF8.self)
    }
}

/// One immutable, append-only snapshot per UI tick, never one per token.
struct ThinkingFrame: Sendable {
    let text: String
    let window: ThinkingWindow

    init(_ text: String) {
        self.text = text
        // Swift counts grapheme clusters, which may span delta boundaries.
        // Count once per frame on the worker, never sum delta.count values.
        window = ThinkingWindow(text, count: text.count, streaming: true)
    }
}

/// Kept local to one contiguous thinking segment on the SSE worker.
struct ThinkingFrameClock {
    private var nextTick = Date.distantPast

    mutating func frame(for text: String, at now: Date) -> ThinkingFrame? {
        guard now >= nextTick, !text.isEmpty else { return nil }
        let frame = ThinkingFrame(text)
        nextTick = now.addingTimeInterval(AssistantBlock.thinkingFlushInterval(forLength: frame.window.total))
        return frame
    }
}

/// A single block within an assistant turn.
final class AssistantBlock: Identifiable, ObservableObject {
    let id = UUID()
    @Published var kind: AssistantBlockKind
    @Published var content: String {
        didSet {
            cachedThinkingCount = nil
            cachedThinkingWindow = nil
        }
    }

    // MARK: Thinking block performance (T-thinking-render-perf-ios)

    /// Not @Published: the single content assignment below invalidates the
    /// row. Historical blocks pay the count cost only on first display.
    private var cachedThinkingCount: Int?
    private var cachedThinkingWindow: ThinkingWindow?
    private var pendingThinking: ThinkingFrame?
    private var thinkingDeferredSince: Date?

    var thinkingCharacterCount: Int {
        if let cachedThinkingCount { return cachedThinkingCount }
        let count = content.count
        cachedThinkingCount = count
        return count
    }

    func thinkingWindow(streaming: Bool) -> ThinkingWindow {
        if let cachedThinkingWindow, cachedThinkingWindow.streaming == streaming {
            return cachedThinkingWindow
        }
        let window = ThinkingWindow(content, count: thinkingCharacterCount, streaming: streaming)
        cachedThinkingWindow = window
        return window
    }

    // Keep the existing display cadence. Only the SSE worker consults it.
    static let thinkingFlushTiers: [(maxLength: Int, interval: TimeInterval)] = [
        (1_500, 0.25),
        (4_000, 0.45),
        (Int.max, 0.70),
    ]

    /// Flush interval for a thinking buffer of `length` chars (see tier table).
    static func thinkingFlushInterval(forLength length: Int) -> TimeInterval {
        for tier in thinkingFlushTiers where length < tier.maxLength {
            return tier.interval
        }
        return thinkingFlushTiers[thinkingFlushTiers.count - 1].interval
    }

    /// Always replace a deferred frame with the latest full snapshot. The 3s
    /// escape hatch runs only if a suspend really lasts that long. A terminal
    /// event (including cancellation) and an explicit expansion always drain.
    @discardableResult
    func receiveThinkingFrame(_ frame: ThinkingFrame, suspended: Bool, at now: Date) -> Bool {
        guard kind == .thinking else { return false }
        pendingThinking = frame
        if suspended {
            let since = thinkingDeferredSince ?? now
            thinkingDeferredSince = since
            if now.timeIntervalSince(since) < 3 { return true }
        }
        flushThinkingBuffer()
        return false
    }

    func flushThinkingBuffer() {
        guard let frame = pendingThinking else { return }
        pendingThinking = nil
        thinkingDeferredSince = nil
        // A combining mark may grow the UTF-8 buffer without adding a
        // Character. A duplicate .done must not publish the same frame twice.
        guard kind == .thinking, frame.text.utf8.count > content.utf8.count else { return }
        content = frame.text
        cachedThinkingCount = frame.window.total
        cachedThinkingWindow = frame.window
    }

    /// Status for tool blocks (nil for text blocks).
    @Published var toolStatus: ToolBlockStatus?
    /// Local file path for an image (e.g. browser screenshot).
    @Published var imageFilePath: String?
    /// URL associated with browser tool calls (for display in preview).
    @Published var browserURL: String?
    /// LLM-generated concise description of what this tool call does (5-10 words).
    @Published var toolSummary: String?
    /// [T-p1-delegate-task] Child session spawned by this `delegate_task`
    /// block, set by HelperRunner while it runs; after a reload it is parsed
    /// from the persisted result JSON instead.
    @Published var helperChildSessionId: String?
    /// [T-agent-model-identity] Live tier / resolved / effective model of the
    /// agent this `delegate_task` block spawned. Set by HelperRunner at start
    /// and updated in place as the child confirms its model; after a reload
    /// it is parsed from the persisted result JSON instead (HelperBlockInfo).
    @Published var helperModel: HelperModelIdentity?
    /// [T-sub-agents-badge] Which sub agent definition is running this block,
    /// set once the child has actually started. nil while the delegation is
    /// still starting up, which is what lets the card's badge read the generic
    /// "Agent" first and switch to the real name only when there is one.
    @Published var helperAgentName: String?
    /// [T-sub-agents-queue-orphan] This block was persisted as `status:
    /// queued`, but the in-memory queue that would have started it is gone —
    /// the app restarted. Set by the cold-start reconcile rather than read
    /// live, so `HelperBlockInfo.parse` stays pure and off-actor callers
    /// (including the tests) keep working.
    @Published var helperQueueLost: Bool = false
    /// Wall-clock execution duration (display only, not sent to model).
    @Published var toolDuration: TimeInterval?
    /// Timestamp when tool execution started (internal, for computing duration).
    var toolStartTime: Date?
    /// [T-tool-bg-suspended-hint] True when this tool block was force-finalized
    /// because the app was suspended in the background (the same condition that
    /// drives BackgroundInterruptionTracker's banner: a finite background task
    /// expired with no enhanced-background keep-alive). Distinguishes a genuine
    /// OS-suspension from a normal failure / user cancel so the chat capsule can
    /// surface the yellow ⓘ "enable enhanced background" hint only when relevant.
    @Published var wasBackgroundSuspended: Bool = false
    /// Cached parsed markdown for completed text blocks.
    @Published var cachedMarkdown: MarkdownContent?
    /// Cached rendered NSAttributedString for completed text blocks.
    /// Set once when cachedMarkdown is finalized; avoids re-running MarkdownNSRenderer
    /// on every SwiftUI updateUIView triggered by unrelated state changes.
    @Published var cachedAttributedString: NSAttributedString?
    /// The tool_use ID from the provider, used to match with snapshots.
    var toolUseId: String?
    // DB origin only. Model tool ids may repeat and UI UUIDs change on reload.
    var previewSourceRowID: String?
    /// Serialized JSON of the tool input arguments (for introspection in SessionMemoryView, etc.).
    var toolInputArgs: String?
    /// Streaming file content for file_write tool (live content as it arrives).
    @Published var streamingFileContent: String?
    /// Whether a thinking block is expanded (persisted across cell reuse).
    @Published var isThinkingExpanded: Bool = false
    /// True once the user has manually tapped this thinking block's header.
    /// While this is false the view is allowed to auto-expand on stream start
    /// and auto-collapse on stream end; once the user takes control we leave
    /// `isThinkingExpanded` alone so a tap on an earlier (frozen) block can't
    /// be silently undone by a streaming sibling's recomposition.
    @Published var thinkingUserToggled: Bool = false

    init(kind: AssistantBlockKind, content: String, toolStatus: ToolBlockStatus? = nil, toolUseId: String? = nil) {
        self.kind = kind
        self.content = content
        self.toolStatus = toolStatus
        self.toolUseId = toolUseId
    }

    /// Concise one-line description for compact tool card display.
    var toolDescription: String {
        switch kind {
        case .text, .thinking:
            return ""
        case .shellTool(let command):
            if !command.isEmpty { return command }
            // Parse from content: "$ <command>\n..."
            if content.hasPrefix("$ ") {
                let firstLine = content.prefix(while: { $0 != "\n" })
                return String(firstLine.dropFirst(2))
            }
            return "Shell command"
        case .browserTool(let action):
            if !action.isEmpty { return action }
            if content.hasPrefix("Browser: ") {
                let firstLine = content.prefix(while: { $0 != "\n" })
                return String(firstLine.dropFirst(9))
            }
            return "Browser action"
        case .fileReadTool(let path):
            let name = (path as NSString).lastPathComponent
            return (!path.isEmpty && name != "/" && name.contains(".")) ? name : "Read file"
        case .fileWriteTool(let path):
            let name = (path as NSString).lastPathComponent
            return (!path.isEmpty && name != "/" && name.contains(".")) ? name : "Write file"
        case .delegateTool(let title):
            return title.isEmpty ? (ToolDisplayTitle.fixed(forToolName: SubAgentDefinition.toolName) ?? "") : title
        case .userAskTool:
            return ToolDisplayTitle.fixed(forToolName: UserAskTool.name) ?? ""
        case .fileEditTool(let path):
            let name = (path as NSString).lastPathComponent
            return (!path.isEmpty && name != "/" && name.contains(".")) ? name : "Edit file"
        case .readImageTool(let path):
            let name = (path as NSString).lastPathComponent
            return (!path.isEmpty && name != "/" && name.contains(".")) ? name : "Read image"
        case .memoryTool(let action):
            return action.isEmpty ? "Memory" : action
        case .info:
            return ""
        }
    }
}

enum AssistantBlockKind: Equatable {
    case text
    case thinking
    case shellTool(command: String)
    case fileReadTool(path: String)
    case fileWriteTool(path: String)
    case fileEditTool(path: String)
    case browserTool(action: String)
    case readImageTool(path: String)
    case memoryTool(action: String)
    /// [T-p1-delegate-task] A `delegate_task` call: `title` is the helper's
    /// tool_title. The block's content is a live progress line while the
    /// helper runs and the result JSON afterwards.
    case delegateTool(title: String)
    /// [T-user-ask] A `user_ask` call: the interactive question card. Its
    /// questions come from `toolInputArgs`; `content` holds the result JSON
    /// once answered; live state is in UserAskCenter (keyed by toolUseId).
    case userAskTool
    case info
}

// BEGIN ToolDisplayTitle
/// [T-preview-tool-title] Titles for tools whose label does not come from
/// their arguments, shared by the chat (tool card / status bar, via
/// `AssistantBlock.toolDescription`) and the session list preview
/// (`ChatStore.summarizeToolUse`). The list used to keep its own name switch,
/// which had no entry for these, so a session waiting on a question showed
/// "🔧 user_ask" while the chat said "Question for you".
enum ToolDisplayTitle {
    static func fixed(forToolName name: String) -> String? {
        switch name {
        case UserAskTool.name: return AppLocalized("Question for you")
        case SubAgentDefinition.toolName: return AppLocalized("Agent")
        default: return nil
        }
    }
}
// END ToolDisplayTitle

enum KernelStatus: Equatable {
    case notBooted
    case booting
    case booted
    case failed(String)
}

/// A tool snapshot item for UI display in the snapshot bar.
struct DeferredToolRow: Hashable {
    let session: String
    let row: String
    let tool: String
}

struct ToolSnapshotItem: Identifiable {
    var deferredRow: DeferredToolRow? = nil
    let id: String          // toolUseId
    let toolName: String
    let snapshot: ToolSnapshot
    let mediaResolver: (MediaRef) -> URL
}

/// An attachment queued for the next message (stored in Caches).
struct InputAttachment: Identifiable {
    let id: UUID
    var fileName: String
    /// URL in the app's Caches directory. For a `.loading` placeholder this is a
    /// dummy URL with no file on disk yet; it's replaced when the load finishes.
    var cacheURL: URL
    var kind: Kind
    /// Load lifecycle. Photo-library picks insert `.loading` placeholders
    /// immediately, then flip to `.ready` (success) or `.failed` (error) as each
    /// concurrent `loadTransferable` completes. Non-picker attachments are
    /// `.ready` by default so all existing construction sites are unchanged.
    var loadState: LoadState
    /// Kept only for the visible failed chip; lets the user distinguish a stale
    /// cloud-status error from access denial, timeout, or an unsupported file.
    var loadError: String?

    enum Kind {
        case image      // JPEG/PNG/GIF/WebP
        case video      // MP4/MOV/etc.
        case document   // PDF or other file
    }

    enum LoadState: Equatable {
        case ready
        case loading
        case failed
    }

    init(id: UUID = UUID(), fileName: String, cacheURL: URL, kind: Kind,
         loadState: LoadState = .ready, loadError: String? = nil) {
        self.id = id
        self.fileName = fileName
        self.cacheURL = cacheURL
        self.kind = kind
        self.loadState = loadState
        self.loadError = loadError
    }

    /// A loading placeholder shown the instant photos are picked, before bytes
    /// finish loading. `id` is supplied so the async load can find & replace it.
    static func loadingPlaceholder(id: UUID, kind: Kind) -> InputAttachment {
        InputAttachment(
            id: id,
            fileName: "",
            cacheURL: URL(fileURLWithPath: "/dev/null"),
            kind: kind,
            loadState: .loading
        )
    }
}


// MARK: - [T-message-footer] 消息时间、引用与追加

/// 消息底部的时间文案：中文按「2026年12月28日星期一晚上22点30分40秒」输出，
/// 其他语言回退到系统的完整日期 + 中等时间格式。Formatter 缓存为静态属性，
/// 列表每行都要调用，不能每次新建。
enum MessageTimestamp {
    private static let zhLocale = Locale(identifier: "zh_CN")

    private static let zhDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = zhLocale
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy年M月d日EEEE"
        return f
    }()

    private static let fallbackFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .medium
        return f
    }()

    /// 小时段：0-4 凌晨、5-7 早上、8-11 上午、12 中午、13-17 下午、18-23 晚上。
    static func period(for hour: Int) -> String {
        switch hour {
        case 0...4: return "凌晨"
        case 5...7: return "早上"
        case 8...11: return "上午"
        case 12: return "中午"
        case 13...17: return "下午"
        default: return "晚上"
        }
    }

    /// 发给模型的短时间戳，固定格式、不受界面语言影响。
    static func modelString(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }

    static func string(for date: Date, locale: Locale = .current) -> String {
        // `Locale.language` 是 iOS 16+；工程最低 iOS 15，用标识前缀判断。
        if locale.identifier.lowercased().hasPrefix("zh") {
            let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
            let hour = comps.hour ?? 0
            let minute = comps.minute ?? 0
            let second = comps.second ?? 0
            return zhDateFormatter.string(from: date)
                + period(for: hour)
                + String(format: "%d点%02d分%02d秒", hour, minute, second)
        }
        fallbackFormatter.locale = locale
        return fallbackFormatter.string(from: date)
    }
}

/// 一条引用：引用的是发送那一刻的快照，原消息后来被删也不影响。
struct MessageQuote: Equatable {
    /// 被引用消息的 id（用于点引用卡跳回原消息）。
    let messageId: String
    /// 展示用的角色文案：「用户」/「助手」。
    let roleLabel: String
    let date: Date
    /// 引用片段（已截断）。
    let snippet: String
}

/// 引用 / 追加都写进用户消息正文的标记里，和 `<user-attached-files>` 同一思路：
/// 模型直接读到引用块与追加说明，界面显示时再剥掉并渲染成引用卡和「追加」标签。
/// 这样不用改数据库结构，旧消息、同步、导出都自然兼容。
enum UserMessageMarkers {
    static let appendHeader = "[追加到上一条用户指令，不是新任务]"
    static let quoteOpen = "<user-quote "
    static let quoteClose = "</user-quote>"
    /// 引用片段上限：够模型理解上下文，又不至于把一条长回复整段复制进去。
    static let snippetLimit = 1500

    /// 界面里展示的短片段（一行、最多 80 字）。
    static func shortSnippet(_ text: String) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return oneLine.count > 80 ? String(oneLine.prefix(80)) + "…" : oneLine
    }

    /// 从一条消息取引用片段。
    static func snippet(of content: String) -> String {
        let body = parse(content).body
        return body.count > snippetLimit ? String(body.prefix(snippetLimit)) + "\n…" : body
    }

    /// 把引用与追加拼成真正发给模型的内容。
    static func compose(quote: MessageQuote?, append: Bool, body: String) -> String {
        var out = ""
        if let q = quote {
            let stamp = MessageTimestamp.modelString(for: q.date)
            out += "\(quoteOpen)id=\"\(q.messageId)\" role=\"\(q.roleLabel)\" at=\"\(stamp)\">\n"
            out += "[引用 \(q.roleLabel) \(stamp) 的消息]\n"
            let quoted = q.snippet.split(separator: "\n", omittingEmptySubsequences: false)
                .map { "> \($0)" }.joined(separator: "\n")
            out += quoted + "\n\(quoteClose)\n\n"
        }
        if append { out += appendHeader + "\n" }
        return out + body
    }

    /// 解析出引用 / 是否追加 / 干净正文。
    static func parse(_ content: String) -> (quote: MessageQuote?, isAppend: Bool, body: String) {
        var text = content
        var quote: MessageQuote?
        if let start = text.range(of: quoteOpen),
           let end = text.range(of: quoteClose, range: start.upperBound..<text.endIndex) {
            let header = String(text[start.upperBound..<end.lowerBound])
            let lines = header.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let attrs = attributeValue(header: String(lines.first ?? "").replacingOccurrences(of: ">", with: ""))
            var snippetLines: [String] = []
            if lines.count > 1 {
                snippetLines = lines[1].split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            }
            // 第一行是给人看的 `[引用 助手 时间 的消息]` 说明，不进片段。
            if let first = snippetLines.first, first.hasPrefix("[引用") { snippetLines.removeFirst() }
            let snippet = snippetLines
                .map { $0.hasPrefix("> ") ? String($0.dropFirst(2)) : $0 }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            quote = MessageQuote(messageId: attrs["id"] ?? "", roleLabel: attrs["role"] ?? "消息",
                                 date: parseDate(attrs["at"]), snippet: snippet)
            text = String(text[text.startIndex..<start.lowerBound] + text[end.upperBound...])
        }
        var append = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(appendHeader) {
            append = true
            text = String(trimmed.dropFirst(appendHeader.count))
        }
        return (quote, append, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 显示用正文：剥掉引用块与追加说明。
    static func body(_ content: String) -> String { parse(content).body }

    private static func attributeValue(header: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in header.split(separator: " ") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            out[String(kv[0])] = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return out
    }

    private static func parseDate(_ raw: String?) -> Date {
        guard let raw, !raw.isEmpty else { return Date(timeIntervalSince1970: 0) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: raw) ?? Date(timeIntervalSince1970: 0)
    }
}
