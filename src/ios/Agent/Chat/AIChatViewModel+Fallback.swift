import Foundation

private let logger = AppLogger(category: "AIChatVM")

// One source of truth for abnormal-pause, handshake, stream and boot recovery.
// Original attempt is not a retry. Seven retries wait 65 seconds in total.
enum ChatPauseRecoveryPolicy {
    static let delays = [5, 5, 10, 5, 10, 20, 10]
    /// [T-combo-retry-3] 自定义组合（多选）场景的阶梯：3 次、共 20 秒。
    /// 组合本身有多个候选，在这里死等 65 秒远不如早点换下一个模型 ——
    /// 换一个通常立刻就能出结果。
    static let combinationDelays = [5, 5, 10]
}

// BEGIN ChatRecoveryBudget
/// One episode spans handshake, lazy SSE, a changed request and outer recovery.
/// An open stream/heartbeat is NOT success. Only a settled response re-arms it.
struct ChatRecoveryBudget {
    struct Wait: Equatable {
        let seconds: Int
        let attempt: Int  // zero is a single recovery probe, NOT retry #1
        let limit: Int
    }
    private var probed = false
    private var used = 0
    mutating func reserve(_ cause: ChatFailure, combination: Bool, allowRetries: Bool = true) -> Wait? {
        guard let grace = cause.grace else { return nil }
        let delays = combination ? ChatPauseRecoveryPolicy.combinationDelays : ChatPauseRecoveryPolicy.delays
        if !probed {
            probed = true
            return Wait(seconds: grace, attempt: 0, limit: delays.count)
        }
        guard allowRetries, used < delays.count else { return nil }
        used += 1
        return Wait(seconds: delays[used - 1], attempt: used, limit: delays.count)
    }
}

struct ChatRecoveryRoute {
    struct Target {
        let entry: String
        let instance: String
        let model: String
        let endpoint: String
        var credential: Int? = nil
        var account: String? = nil
    }
    private var visited = Set<String>()
    private var instances = Set<String>()
    private var credentials = Set<Int>()
    private var accounts = Set<String>()
    var needsScope: Bool { !credentials.isEmpty || !accounts.isEmpty }
    private var endpoints = Set<String>()
    private var models = Set<String>()
    mutating func exclude(_ cause: ChatFailure, target: Target) {
        visited.insert(target.entry)
        switch cause {
        case .credential:
            instances.insert(target.instance)
            if let value = target.credential { credentials.insert(value) }
        case .account:
            instances.insert(target.instance)
            if let value = target.account { accounts.insert(value) }
            if let value = target.credential { credentials.insert(value) }
        case .endpoint: endpoints.insert(target.endpoint)
        case .model, .unsupportedTools: models.insert(target.instance + "\u{0}" + target.model)
        default: break
        }
    }
    func allows(_ t: Target) -> Bool {
        if let value = t.credential, credentials.contains(value) { return false }
        if let value = t.account, accounts.contains(value) { return false }
        return !visited.contains(t.entry) && !instances.contains(t.instance) && !endpoints.contains(t.endpoint)
            && !models.contains(t.instance + "\u{0}" + t.model)
    }
}
// END ChatRecoveryBudget

@MainActor
final class ChatRecoveryEpisode {
    let run: UUID
    let session: String?
    var combination: Bool
    var checkingReplay = false
    var completedTools = Set<String>()
    var budget = ChatRecoveryBudget()
    var route = ChatRecoveryRoute()
    var stopped = false
    var compacted = false
    var shrunk = false
    var triedWithoutThinking = Set<String>()
    var trail: [(model: String, instance: String, reason: String)] = []
    func succeeded() {
        checkingReplay = false
        budget = ChatRecoveryBudget()
        route = ChatRecoveryRoute()
        shrunk = false
        compacted = false
        triedWithoutThinking.removeAll()
        trail.removeAll()
    }

    init(run: UUID, session: String?, combination: Bool) {
        self.run = run
        self.session = session
        self.combination = combination
    }
}

extension AIChatViewModel {
    func ownsRecovery(_ episode: ChatRecoveryEpisode) -> Bool {
        !Task.isCancelled && !userDidCancel && sessionId == episode.session &&
            receivedOutputRunID == episode.run && chatRecovery === episode
    }

    func requireRecoveryOwner(_ episode: ChatRecoveryEpisode, row: ChatMessage? = nil) throws {
        try Task.checkCancellation()
        guard ownsRecovery(episode) else { throw CancellationError() }
        if let row, !messages.contains(where: { $0.id == row.id }) { throw CancellationError() }
    }

    /// Exactly one cancellation-aware clock. No task, notification, pause or cue
    /// is scheduled while the current request is still recoverable.
    func waitForChatRecovery(_ episode: ChatRecoveryEpisode, cause: ChatFailure,
                             row: ChatMessage?, entryId: String?, allowRetries: Bool = true) async throws -> Bool {
        try requireRecoveryOwner(episode, row: row)
        guard let wait = episode.budget.reserve(cause, combination: episode.combination, allowRetries: allowRetries) else { return false }
        if let sid = sessionId, cause == .network {
            SessionConnectionHealth.shared.disconnected(sid, detail: "连接已断开，正在自动恢复")
        }
        let probe = wait.attempt == 0
        let action = probe ? "正在自动恢复" : "自动重试（\(wait.attempt)/\(wait.limit)）"
        if !probe {
            RetryLogStore.shared.record(RetryLogEvent(kind: .autoRetry, attempt: wait.attempt,
                maxAttempts: wait.limit, delaySeconds: wait.seconds, reason: cause.summary,
                model: retryLogModelLabel(entryId: entryId)), key: retryLogKey)
        }
        var notice = ""
        autoRetryAttempt = wait.attempt
        defer {
            if chatRecovery === episode, receivedOutputRunID == episode.run, sessionId == episode.session {
                autoRetryAttempt = 0
                autoRetryCountdown = 0
                if row?.error == notice { row?.error = nil }
                if row == nil, errorMessage == notice { errorMessage = nil }
            }
        }
        for remaining in stride(from: wait.seconds, through: 1, by: -1) {
            if pendingModelSwitch { break }
            try requireRecoveryOwner(episode, row: row)
            autoRetryCountdown = remaining
            notice = "\(cause.summary)，\(action) · \(remaining) 秒"
            if let row { row.error = notice } else { errorMessage = notice }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        try requireRecoveryOwner(episode, row: row)
        return true
    }

    private func recoveryTarget(_ id: String, includeScope: Bool) -> ChatRecoveryRoute.Target {
        let store = ProviderConfigStore.shared
        let entry = store.entry(for: id)
        let instanceID = entry?.providerInstanceId ?? id
        let instance = store.instance(for: instanceID)
        let family = instance?.providerType.rawValue ?? instanceID
        var endpoint = family
        if let instance, instance.effectiveCustomBaseURL != nil {
            let base = instance.resolvedBaseURL(default: "")
            if let url = URLComponents(string: base.url), let host = url.host {
                let scheme = url.scheme?.lowercased() ?? ""
                let port = url.port ?? (scheme == "https" ? 443 : 80)
                var path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if base.appendV1 { path += path.isEmpty ? "v1" : "/v1" }
                endpoint = "\(scheme)://\(host.lowercased()):\(port)/\(path)"
            } else { endpoint = instanceID }
        }
        let scope = includeScope ? instance?.chatScope() : nil
        let namespace = instance?.providerType == .openAIResponses ? "openAI" : family
        let account = (scope?.account).map { "\(namespace):\($0)" }
        return .init(entry: id, instance: instanceID, model: entry?.model.id ?? id,
                     endpoint: endpoint, credential: scope?.credential, account: account)
    }

    func nextChatCandidate(_ episode: ChatRecoveryEpisode, after current: String,
                           groupID: String?, failure: ChatFailure) -> String? {
        let store = ProviderConfigStore.shared
        let scoped = failure == .credential || failure == .account
        episode.route.exclude(failure, target: recoveryTarget(current, includeScope: scoped))
        let binding = sessionId.flatMap { store.binding(for: $0) }
        let allowed: [String]
        if let ids = binding?.temporaryEntries, !ids.isEmpty {
            guard ids.count > 1 else { return nil }
            allowed = ids
        } else if !episode.combination, let groupID, let group = store.group(for: groupID) {
            if let binding {
                guard case .group(let boundID, _) = binding.primarySource, boundID == groupID else { return nil }
            }
            allowed = group.memberEntryIds
        } else { return nil }
        guard !pendingModelSwitch, !allowed.isEmpty else { return nil }
        let start = (allowed.firstIndex(of: current) ?? -1) + 1
        for offset in allowed.indices {
            let id = allowed[(start + offset) % allowed.count]
            guard let entry = store.entry(for: id), !entry.isHidden,
                  let instance = store.instance(for: entry.providerInstanceId), instance.isEnabled,
                  instance.hasAnyCredential,
                  episode.route.allows(recoveryTarget(id, includeScope: episode.route.needsScope)) else { continue }
            return id
        }
        return nil
    }

    /// A managed request opens once. Handshake errors and errors raised by a
    /// lazy SSE sequence escape to the SAME owner, before any tool dispatch.
    func openChatAttempt(provider: any AgentProvider, entryID: String?, history: [AgentMessage],
                         prompt: String?, tools: [AgentToolDefinition], model: LLMModel,
                         input: Int, row: ChatMessage, episode: ChatRecoveryEpisode,
                         state: ChatModelRequestCache) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        try requireRecoveryOwner(episode, row: row)
        if let problem = providerProblem(forEntryId: entryID) {
            throw LLMError.providerError(message: ProviderAvailabilityRules.message(problem.problem, identity: problem.identity))
        }
        let key = chatRequestKey(provider: provider, entryId: entryID)
        let request: ChatModelRequestCache.Request
        if let saved = state.request(for: key) {
            request = saved
        } else {
            let entry = entryID.flatMap { ProviderConfigStore.shared.entry(for: $0) } ?? resolveCurrentEntry()
            let requested = sessionId.flatMap { ProviderConfigStore.shared.inferenceConfig(for: $0)?.thinkingLevel } ?? .off
            let level = ChatExecutionControl.shared.effectiveThinkingLevel(for: self, entry: entry,
                messages: history, userLevel: min(requested, entry?.effectiveMaxThinkingLevel ?? requested))
            request = .init(key: key, provider: provider, messages: history,
                systemPrompt: prompt.map { applyingExecutionMode(to: $0) }, tools: toolsForExecutionMode(tools),
                maxTokens: dynamicMaxTokens(provider: provider, model: model, lastContextTokens: input),
                thinkingLevel: episode.triedWithoutThinking.contains(key) ? .off : level, entryId: entryID)
            state.remember(request)
        }
        let probe = ModelConnectionProbe()
        modelConnectionProbe = probe
        if let sid = sessionId { SessionConnectionHealth.shared.begin(sid, token: probe.token, timing: probe.timing) }
        try requireRecoveryOwner(episode, row: row)
        let stream = try await ModelConnectionProbe.$current.withValue(probe) {
            try await request.provider.streamAgentMessage(messages: request.messages, systemPrompt: request.systemPrompt,
                tools: request.tools, maxTokens: request.maxTokens, thinkingLevel: request.thinkingLevel)
        }
        try requireRecoveryOwner(episode, row: row)
        return stream
    }
}

/// Preserve the exact payload and execution settings through handshake and SSE retries.
@MainActor
final class ChatModelRequestCache {
    struct Request {
        let key: String
        let provider: any AgentProvider
        let messages: [AgentMessage]
        let systemPrompt: String?
        let tools: [AgentToolDefinition]
        let maxTokens: Int
        let thinkingLevel: ThinkingLevel
        let entryId: String?
    }
    private var requests: [String: Request] = [:]
    func request(for key: String) -> Request? { requests[key] }
    func remember(_ request: Request) { requests[request.key] = request }
}

extension AIChatViewModel {
    /// Entry id distinguishes two configured instances serving the same model.
    private func chatRequestKey(provider: any AgentProvider, entryId: String?) -> String {
        entryId ?? "\(provider.name)|\(provider.model.id)"
    }

    /// 当前会话是不是「自定义组合」场景（temporaryEntries 有多于一条）。
    /// fallback 候选也走同一判据，确保「3 次重试」与「切下一个」用同一份事实。
    var isCombinationContext: Bool {
        guard let sid = sessionId,
              let temps = ProviderConfigStore.shared.binding(for: sid)?.temporaryEntries
        else { return false }
        return temps.count > 1
    }

    func groupExhaustedError(fallbackTrail: [(model: String, instance: String, reason: String)],
                             finalError: Error) -> Error {
        guard !fallbackTrail.isEmpty else { return finalError }
        let trailLines = fallbackTrail.map { "⚠️ \($0.model) (\($0.instance)): \($0.reason)" }
        let finalDesc = (finalError as? LocalizedError)?.errorDescription ?? finalError.localizedDescription
        return LLMError.providerError(message: trailLines.joined(separator: "\n") + "\n" + finalDesc)
    }
}

// MARK: - Provider still usable? [T-provider-live-check]

// BEGIN ProviderAvailabilityRules
/// Whether the provider instance behind a model entry can still be used, and
/// what a request about to be sent should do when it cannot. Pure: no store,
/// no view model - the callers pass in what they looked up.
enum ProviderAvailabilityRules {
    /// Who a provider object was built for, remembered when it is built.
    /// Removing a provider also removes its model entries, so by the time the
    /// check fails the store can no longer say which model or provider it was.
    struct Identity: Equatable {
        let entryId: String
        let modelName: String
        let instanceId: String
        let instanceLabel: String
    }

    enum Problem: Equatable {
        /// The provider instance is no longer in the config.
        case removed
        /// The provider instance is switched off in Settings.
        case disabled
    }

    /// Only these two make a provider unusable here. A hidden model entry is
    /// a list-display choice and does not; neither does a missing model entry
    /// on a provider that is still present and enabled.
    static func problem(instanceExists: Bool, instanceEnabled: Bool) -> Problem? {
        if !instanceExists { return .removed }
        if !instanceEnabled { return .disabled }
        return nil
    }

    enum Step: Equatable {
        /// Switch to this group member and check it too.
        case advance(to: String)
        /// No group to take another member from.
        case failNoGroup
        /// A group, but no member left that is usable and not yet tried.
        case failExhausted
    }

    /// What to do about an unusable provider. `candidate` is the router's next
    /// member (already filtered to usable ones), nil when it has none.
    /// `tried` holds every member this request has been on, so the same one is
    /// never picked twice and the walk always ends.
    static func nextStep(hasGroup: Bool, candidate: String?, tried: Set<String>) -> Step {
        guard hasGroup else { return .failNoGroup }
        guard let candidate, !tried.contains(candidate) else { return .failExhausted }
        return .advance(to: candidate)
    }

    /// The short reason on a fallback trail line.
    static func reason(_ problem: Problem) -> String {
        switch problem {
        case .removed: return AppLocalized("Provider removed")
        case .disabled: return AppLocalized("Provider disabled")
        }
    }

    /// The whole error, when there is nothing to fall back to.
    static func message(_ problem: Problem, identity: Identity) -> String {
        switch problem {
        case .removed:
            return AppLocalized("The provider \(identity.instanceLabel) was removed, so \(identity.modelName) can no longer be used. Choose another model to continue.")
        case .disabled:
            return AppLocalized("The provider \(identity.instanceLabel) is disabled, so \(identity.modelName) cannot be used. Enable it in Settings or choose another model to continue.")
        }
    }
}
// END ProviderAvailabilityRules

extension AIChatViewModel {
    /// Remember who a provider object is being built for (see `Identity`).
    func noteProviderIdentity(for entry: ModelEntry) {
        let label = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
        providerIdentities[entry.id] = ProviderAvailabilityRules.Identity(
            entryId: entry.id, modelName: entry.model.displayName,
            instanceId: entry.providerInstanceId, instanceLabel: label)
    }

    /// The reason the provider behind `entryId` can no longer be used, or nil
    /// when it can - or when nothing is known about it, which never blocks.
    ///
    /// Cost per request: one dictionary read, and `instance(for:)`, a scan of
    /// the provider instances (tens at most). No I/O; all on the main actor
    /// the caller is already on.
    func providerProblem(forEntryId entryId: String?) -> (problem: ProviderAvailabilityRules.Problem, identity: ProviderAvailabilityRules.Identity)? {
        guard let entryId else { return nil }
        let store = ProviderConfigStore.shared
        let known = providerIdentities[entryId] ?? store.entry(for: entryId).map { entry in
            ProviderAvailabilityRules.Identity(
                entryId: entry.id, modelName: entry.model.displayName,
                instanceId: entry.providerInstanceId,
                instanceLabel: store.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider)
        }
        guard let known else { return nil }
        let instance = store.instance(for: known.instanceId)
        guard let problem = ProviderAvailabilityRules.problem(
            instanceExists: instance != nil, instanceEnabled: instance?.isEnabled ?? false) else { return nil }
        return (problem, known)
    }
}

// MARK: - Retry log (one run) [T-retry-log-sheet]

// BEGIN RetryLogTypes
/// One retry-related event of an agent run, for the yellow retry marker in
/// front of "<name> is thinking…" and the details sheet it opens.
///
/// In memory only, for the current generation: the marker shows only WHILE a
/// retry is under way (an event is still pending) and the log is dropped
/// when the run ends - nothing is persisted on the message, and nothing is
/// left in the bubble afterwards. The existing persisted
/// `ChatMessage.streamInterruptCount` keeps being counted and synced as
/// before; only its "↻ N" badge is gone.
struct RetryLogEvent: Identifiable, Equatable {
    enum Kind: Equatable {
        /// A countdown before re-sending a request that failed to open.
        case autoRetry
        /// The stream broke off mid-reply; the turn is re-requested.
        case streamInterrupted
        /// The model group switched to another member.
        case modelSwitch
        /// An empty reply after a tool result; re-asked once with a reminder.
        case emptyResponse
    }
    enum Outcome: Equatable {
        case pending, succeeded, failed
        /// The run ended (stopped, or failed elsewhere) before this resolved.
        case unfinished
    }

    let id = UUID()
    let time = Date()
    let kind: Kind
    var attempt: Int? = nil
    var maxAttempts: Int? = nil
    var delaySeconds: Int? = nil
    var reason: String
    var model: String
    var switchedTo: String? = nil
    var outcome: Outcome = .pending
}

/// The retry events of each conversation's current run, keyed by
/// `AIChatViewModel.retryLogKey`. A run clears its key when it starts and
/// drops it when it ends (a one-line summary goes to the log).
@MainActor
final class RetryLogStore: ObservableObject {
    static let shared = RetryLogStore()
    @Published private(set) var events: [String: [RetryLogEvent]] = [:]

    func events(for key: String) -> [RetryLogEvent] { events[key] ?? [] }

    /// A retry is under way: started, and not yet recovered, failed for good
    /// or stopped. Drives the marker's visibility.
    func isRetrying(key: String) -> Bool {
        events[key]?.contains { $0.outcome == .pending } ?? false
    }

    func beginRun(key: String) {
        if events[key] != nil { events[key] = nil }
    }

    func record(_ event: RetryLogEvent, key: String) {
        events[key, default: []].append(event)
        logger.info("[RetryLog] key=\(key.prefix(8)) +\(String(describing: event.kind)) attempt=\(event.attempt.map(String.init) ?? "-")/\(event.maxAttempts.map(String.init) ?? "-") model=\(event.model) total=\(self.events[key]?.count ?? 0)")
    }

    /// Settle the run's still-pending events - all of them, or only `kind`.
    /// The auto-retry ladder settles just its own rows: a stream interruption
    /// before it may still recover through a model switch afterwards.
    func resolvePending(key: String, outcome: RetryLogEvent.Outcome, kind: RetryLogEvent.Kind? = nil) {
        func matches(_ e: RetryLogEvent) -> Bool { e.outcome == .pending && (kind == nil || e.kind == kind) }
        guard var list = events[key], list.contains(where: matches) else { return }
        for i in list.indices where matches(list[i]) { list[i].outcome = outcome }
        events[key] = list
    }

    /// The run is over (finished, failed, or stopped): settle and drop its log.
    func endRun(key: String) {
        guard let list = events[key] else { return }
        let pending = list.filter { $0.outcome == .pending }.count
        let summary = list.map { "\($0.kind)/\($0.outcome == .pending ? "unfinished" : String(describing: $0.outcome))" }
            .joined(separator: ",")
        logger.info("[RetryLog] key=\(key.prefix(8)) run ended: \(list.count) event(s), \(pending) unfinished [\(summary)]")
        events[key] = nil
    }
}
// END RetryLogTypes

extension AIChatViewModel {
    /// Which conversation a retry event belongs to; also handed to the footer
    /// that draws the marker. A draft with no session yet keys by this VM.
    var retryLogKey: String { sessionId ?? "vm-\(vmInstanceId)" }

    /// "Model (Instance)", the same shape as the fallback trail lines.
    func retryLogModelLabel(entryId: String?) -> String {
        guard let eid = entryId, let entry = ProviderConfigStore.shared.entry(for: eid) else {
            return AppLocalized("Unknown model")
        }
        let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
        return "\(entry.model.displayName) (\(inst))"
    }

    nonisolated static func retryLogReason(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
