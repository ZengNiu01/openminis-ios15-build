import ApelinCore
import SwiftUI
import AVFoundation

private let pickerLog = AppLogger(category: "UnifiedPicker")

/// Local picker preference, independent of provider config/export and model
/// availability. A removed/hidden/filtered model simply cannot become a row.
@MainActor enum ProviderModelRecency {
    static let key = "modelPicker.lastUsedEntryByProvider"
    static let revisionKey = "modelPicker.lastUsedEntryRevision"
    static var revision: Int { UserDefaults.standard.integer(forKey: revisionKey) }
    private static let orderKey = "modelPicker.recentProviderInstanceIDs"
    static var providerOrder: [String] { UserDefaults.standard.stringArray(forKey: orderKey) ?? [] }

    static func rememberProviders(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let previous = providerOrder
        var seen = Set<String>()
        let next = (Array(ids.reversed()) + previous).filter { seen.insert($0).inserted }
        if next != previous { UserDefaults.standard.set(next, forKey: orderKey) }
    }

    static func remember(_ entry: ModelEntry) {
        // Returning to the same model after using a different provider counts too.
        rememberProviders([entry.providerInstanceId])
        var rows = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        guard rows[entry.providerInstanceId] != entry.id else { return }
        rows[entry.providerInstanceId] = entry.id
        UserDefaults.standard.set(rows, forKey: key)
        UserDefaults.standard.set(revision + 1, forKey: revisionKey)
    }
    static func lastID(for providerID: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[providerID]
    }
    static func ordered(_ entries: [ModelEntry], providerID: String) -> [ModelEntry] {
        guard let id = lastID(for: providerID), let last = entries.first(where: { $0.id == id }) else { return entries }
        return [last] + entries.filter { $0.id != id }
    }
}

// MARK: - Virtual System Voice Entries

extension ModelEntry {
    /// System ASR — Online (server-based / cloud). Higher accuracy + more languages,
    /// but needs network, caps at 1 min / request and 1000 requests/hour per device,
    /// and uploads audio to Apple. `system-asr` (no suffix) kept as the legacy /
    /// default id so old selections still resolve.
    static let systemASROnline = ModelEntry(
        uuid: "system-asr-online",
        providerInstanceId: SystemVoiceProvider.builtinProviderId,
        model: LLMModel(
            id: "system-asr-online",
            displayName: AppLocalized("System Recognition (Online)", comment: "Built-in cloud ASR option"),
            provider: "system",
            modalityOverride: [.audioInput]
        ),
        isHidden: true
    )
    /// System ASR — Offline (on-device). Fully offline, no time/rate limits, audio
    /// stays on device, and the recognition-language switch actually matters
    /// (on-device is monolingual per locale). Falls back to Online when the chosen
    /// language has no on-device model.
    static let systemASROffline = ModelEntry(
        uuid: "system-asr-offline",
        providerInstanceId: SystemVoiceProvider.builtinProviderId,
        model: LLMModel(
            id: "system-asr-offline",
            displayName: AppLocalized("System Recognition (Offline)", comment: "Built-in on-device ASR option"),
            provider: "system",
            modalityOverride: [.audioInput]
        ),
        isHidden: true
    )
    /// Legacy/default ASR entry (maps to Offline-preferred behavior). Retained so
    /// existing "…/system-asr" references and the bare sentinel keep resolving.
    static let systemASR = ModelEntry(
        uuid: "system-asr",
        providerInstanceId: SystemVoiceProvider.builtinProviderId,
        model: LLMModel(
            id: "system-asr",
            displayName: AppLocalized("System Speech Recognition", comment: "Built-in ASR option"),
            provider: "system",
            modalityOverride: [.audioInput]
        ),
        isHidden: true
    )
    static let systemTTS = ModelEntry(
        uuid: "system-tts",
        providerInstanceId: SystemVoiceProvider.builtinProviderId,
        model: LLMModel(
            id: "system-tts",
            displayName: AppLocalized("System Voice (Auto)", comment: "Built-in TTS auto-by-language option"),
            provider: "system",
            modalityOverride: [.audioOutput]
        ),
        isHidden: true
    )

    /// One selectable ModelEntry per filtered Apple TTS voice (Stage 1). The
    /// entry id is the composite "<sentinel>/<voice.identifier>" so selection is
    /// preserved through VoiceSelectionStore and resolved back to a concrete
    /// AVSpeechSynthesisVoice at synthesis time. The always-present "System Voice
    /// (Auto)" default (`.systemTTS`) leads the list for by-language auto-select.
    @MainActor
    static func systemTTSVoiceEntries() -> [ModelEntry] {
        // providerInstanceId = the bare sentinel keeps isSystemEntry(...) true;
        // model.id = the voice identifier makes ModelEntry.id (= "{provider}/{model.id}")
        // the composite "<sentinel>/<voice.identifier>" the resolver reads back.
        SystemVoiceCatalog.ttsModels().map { model in
            ModelEntry(
                providerInstanceId: SystemVoiceProvider.builtinProviderId,
                model: model,
                isHidden: true
            )
        }
    }
}

// MARK: - ModelPickerConfig

struct ModelPickerConfig {
    var title: LocalizedStringKey = "Select Model"
    var mode: Mode = .single

    var explicitPreferModality: [ModelModality]?

    var groupScope: GroupScope = .all

    var candidateFilter: ((ModelEntry) -> Bool)?
    var isDisabled: ((ModelEntry) -> Bool)?
    var existingIds: (@MainActor () -> Set<String>)?
    var headerNote: String?
    var showGroups: Bool = true
    var showCreateGroup: Bool = false
    var createGroupDirection: VoiceDirection?
    var dismissOnSelect: Bool = true

    var currentEntryId: (@MainActor () -> String?)?
    var currentGroupId: (@MainActor () -> String?)?

    var onSelect: (@MainActor (ModelEntry) -> Void)?
    var onSelectGroup: (@MainActor (ModelGroup) -> Void)?
    /// [T-multi-picks-model-clears-group] 多选模式下勾了任意具体模型时回调：
    /// 调用方把当前的分组勾选取消掉（模型为准），分组之后仍可手动再勾。
    var onClearGroup: (@MainActor () -> Void)?
    /// Tap on a member row inside an expanded group. Receives the parent group so
    /// the caller can keep the group binding (pin the entry within the group's
    /// strategy) instead of downgrading to a direct-entry binding. Falls back to
    /// `onSelect` when nil.
    var onSelectInGroup: (@MainActor (ModelEntry, ModelGroup) -> Void)?
    /// [T-combo-done-no-combo] 按**勾选顺序**交给调用方（不是 id 排序）：
    /// 这条链就是本会话的故障转移顺序，顺序本身是用户的选择。
    var onAddMulti: (@MainActor ([String]) -> Void)?
    /// 打开时预置的勾选（上次选好的模型），只在多选模式生效。
    var initialSelection: Set<String>? = nil
    /// 初始勾选的**顺序**（来自上次的 temporaryEntries）。缺省时按 id 排序。
    var initialSelectionOrder: [String]? = nil
    /// 关闭时把最终勾选交出去，让调用方决定要不要生成自定义组合。
    var onClose: (@MainActor ([String]) -> Void)?
    /// 自定义组合的读写全部交给调用方：picker 只负责画，存储位置由谁打开
    /// 这个面板决定（会话自己的组合存在会话下，不跨会话）。
    var customCombinations: (() -> [CustomModelCombination])?
    var customSlotPending: (() -> Bool)?
    var onAddCustomSlot: (() -> Void)?
    var onRemoveCustomCombination: ((String) -> Void)?
    var onRenameCustomCombination: ((String, String) -> Void)?
    /// 切换组合的「全局」开关：打开后所有会话都能用这条组合。
    var onSetCustomCombinationGlobal: ((String, Bool) -> Void)?

    var checksProviders = false

    enum Mode { case single, multi }
    enum GroupScope {
        case all
        case single(String?)
        case none
    }

    @MainActor
    var effectivePreferModality: [ModelModality]? {
        if let explicit = explicitPreferModality { return explicit }
        guard case .single(let groupId) = groupScope, let gid = groupId else { return nil }
        let store = ProviderConfigStore.shared
        if gid == store.voiceInputGroupId  { return [.audioInput] }
        if gid == store.voiceOutputGroupId { return [.audioOutput] }
        // [T-ios-vision-group #182] Adding models to the Vision Group surfaces
        // image-capable models first — a text-only member there would be dead
        // weight the resolver silently filters out.
        if gid == store.visionGroupId      { return [.imageInput] }
        return nil
    }

    // MARK: - Factory Methods

    /// Whether `model` can serve the voice direction: dedicated voice model OR
    /// multimodal with the required audio modality (chat-based transcription).
    /// A catalog-tagged OpenRouter model is judged by its voice role
    /// ([T-openrouter-voice-catalog]); everything else keeps the audio-bit rule.
    private static func canServe(_ model: LLMModel, direction: VoiceDirection) -> Bool {
        direction == .input ? model.isVoiceInputCandidate : model.isVoiceOutputCandidate
    }

    @MainActor
    static func voiceInput() -> ModelPickerConfig {
        let store = ProviderConfigStore.shared
        let selection = VoiceSelectionStore.shared
        return ModelPickerConfig(
            title: "Voice Input",
            mode: .single,
            explicitPreferModality: [.audioInput],
            groupScope: .single(store.voiceInputGroupId),
            isDisabled: { !canServe($0.model, direction: .input) },
            showCreateGroup: true,
            createGroupDirection: .input,
            // Effective selection mirrors VoiceProviderResolver: explicit override
            // first; with no override the configured group is the selection; with
            // neither, the offline System engine is the effective default.
            currentEntryId: {
                if let sel = selection.inputEntryId { return sel }
                return store.voiceInputGroupId == nil ? VoiceProviderResolver.systemEntryId : nil
            },
            currentGroupId: {
                selection.inputEntryId == nil ? store.voiceInputGroupId : nil
            },
            onSelect: { entry in
                if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                    // Preserve the Online/Offline composite id (entry.id =
                    // "<sentinel>/system-asr-online|offline") so the choice survives;
                    // the bare/legacy System entry collapses to the sentinel.
                    let eid = entry.id
                    selection.inputEntryId = (eid.hasSuffix("/system-asr-online")
                        || eid.hasSuffix("/system-asr-offline")) ? eid : VoiceProviderResolver.systemEntryId
                } else {
                    selection.inputEntryId = entry.id
                }
            },
            onSelectGroup: { group in
                let entries = group.memberEntryIds.compactMap { store.entry(for: $0) }
                if let e = entries.first(where: { canServe($0.model, direction: .input) }) ?? entries.first {
                    selection.inputEntryId = e.id
                }
            }
        )
    }

    @MainActor
    static func voiceOutput() -> ModelPickerConfig {
        let store = ProviderConfigStore.shared
        let selection = VoiceSelectionStore.shared
        return ModelPickerConfig(
            title: "Voice Output",
            mode: .single,
            explicitPreferModality: [.audioOutput],
            groupScope: .single(store.voiceOutputGroupId),
            isDisabled: { !canServe($0.model, direction: .output) },
            showCreateGroup: true,
            createGroupDirection: .output,
            currentEntryId: {
                // An enabled Edge override is the active output entry; show its
                // checkmark on the exact Edge voice row in the list.
                if EdgeVoicePreferences.isEnabled {
                    return EdgeVoiceProvider.builtinProviderId + "/" + EdgeVoicePreferences.voiceID
                }
                if let sel = selection.outputEntryId { return sel }
                return store.voiceOutputGroupId == nil ? VoiceProviderResolver.systemEntryId : nil
            },
            currentGroupId: {
                selection.outputEntryId == nil ? store.voiceOutputGroupId : nil
            },
            onSelect: { entry in
                if EdgeVoiceProvider.isEdgeEntry(entry) {
                    // Picking an Edge voice from this list turns the Edge
                    // override on and selects exactly that voice.
                    EdgeVoicePreferences.voiceID = entry.model.id
                    EdgeVoicePreferences.isEnabled = true
                } else {
                    // Any non-Edge selection leaves the Edge override.
                    EdgeVoicePreferences.isEnabled = false
                }
                if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                    // A specific System voice (composite id "<sentinel>/<voiceId>")
                    // is preserved so synthesis uses that exact AVSpeechSynthesisVoice;
                    // the bare "System Voice (auto)" default collapses to the sentinel.
                    selection.outputEntryId = VoiceProviderResolver.selectedSystemVoiceId(entry.id) != nil
                        ? entry.id
                        : VoiceProviderResolver.systemEntryId
                } else {
                    selection.outputEntryId = entry.id
                }
                VoiceOutputPlayer.shared.resetActiveModel()
            },
            onSelectGroup: { group in
                let entries = group.memberEntryIds.compactMap { store.entry(for: $0) }
                if let e = entries.first(where: { canServe($0.model, direction: .output) }) ?? entries.first {
                    selection.outputEntryId = e.id
                }
                VoiceOutputPlayer.shared.resetActiveModel()
            }
        )
    }

    @MainActor
    static func agentLoopAddModels() -> ModelPickerConfig {
        let store = ProviderConfigStore.shared
        return ModelPickerConfig(
            mode: .multi,
            groupScope: .none,
            existingIds: {
                let entries = Set(store.agentLoopModelEntryIds)
                let groupEntryIds = Set(store.agentLoopGroupIds.compactMap { store.group(for: $0) }.flatMap(\.memberEntryIds))
                return entries.union(groupEntryIds)
            },
            onAddMulti: { ids in for id in ids { store.addAgentLoopEntry(id) } }
        )
    }
}

// MARK: - UnifiedModelPicker

@MainActor struct UnifiedModelPicker: View {
    let config: ModelPickerConfig
    @ObservedObject private var store = ProviderConfigStore.shared
    /// Observed so the System voice rows rebuild when the available-voices roster
    /// changes (Enhanced/Premium pack download, Personal Voice creation).
    @ObservedObject private var systemVoiceRoster = SystemVoiceRoster.shared
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    /// [T-picker-search-debounce] The query the LIST actually filters on (GH#271).
    ///
    /// `searchText` follows the keyboard; this trails it by `searchDebounce`.
    /// Binding the filter straight to `searchText` meant every keystroke ran the
    /// whole filter+sort pass synchronously during view evaluation — at 7,000+
    /// models that is a visible freeze per character. Debouncing collapses a
    /// burst of typing into ONE pass.
    @State private var debouncedSearch = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var selectedEntryIds: Set<String> = []
    /// 勾选的点击顺序。temporaryEntries 用它做故障转移顺序，所以不能用 Set。
    @State private var selectionOrder: [String] = []
    /// 打开面板那一刻已有的勾选。列表只按它置顶，勾选过程中不动。
    @State private var pinnedEntryIds: Set<String> = []
    /// [T-picker-multi-memory] 多选开关上次的状态。关闭之后下次进来必须还是
    /// 关闭 —— 之前只看「有没有回显勾选」就自动打开，用户关掉也不作数。
    @AppStorage("modelPicker.multiSelectEnabled") private var multiSelectEnabled = false
    @State private var expandedGroupIds: Set<String> = []
    @State private var collapsedInstanceIds: Set<String> = []
    @State private var collapseSeeded = false
    @State private var showCreateGroupSheet = false
    /// The 多选 switch in the title bar. Turning it on switches the list into
    /// tick mode: rows show circles, checked ids collect in `selectedEntryIds`,
    /// and Add hands them to `onAddMulti` once. Nothing is written to the model
    /// group store, so a temporary pick leaves no new group behind.
    @State private var multiSelectToggle = false
    /// 自定义组合：勾选/展开/改名状态（只在 picker 存活期间有效）
    @State private var selectedComboId: String?
    @State private var expandedComboIds: Set<String> = []
    @State private var renamingComboId: String?
    @State private var renameDraft = ""
    /// Presents the full Model Groups management page (Settings → Model Groups)
    /// on top of the picker via the "Edit" affordance in the group section header,
    /// so users can reconfigure groups without dismissing the picker and digging
    /// through Settings.
    @State private var showGroupsManager = false
    /// The model row whose Quick Test sheet is open (nil = none). Set by the
    /// per-row bolt button so any model — cloud, group member, or System voice —
    /// can be smoke-tested (speak / text output) without leaving the picker.
    @State private var quickTestEntry: ModelEntry?
    /// [T-picker-provider-edit] The provider whose detail page is open from its
    /// section header's edit button (nil = none).
    @State private var editingProvider: ProviderEditTarget?
    /// [T-quota-badge-ui] The provider whose quota detail sheet is open from its
    /// header pill. Hosted here like `editingProvider`, not on the header.
    @State private var quotaDetailProvider: ProviderEditTarget?

    /// [T-picker-provider-edit] Identifiable wrapper so `.sheet(item:)` can drive
    /// the provider detail page.
    struct ProviderEditTarget: Identifiable, Equatable { let id: String }

    /// [T-picker-provider-edit] The instance a section header's edit button may
    /// open, or nil when there is none: only a provider saved in the store has a
    /// detail page. The built-in System voice section is a synthetic, local-only
    /// instance (never stored) - `instance(for:)` resolves it, but there is
    /// nothing to edit, so it is excluded explicitly as well as by the lookup.
    static func providerEditTarget(forSectionInstanceId id: String,
                                   storedInstanceIds: [String]) -> ProviderEditTarget? {
        guard !id.isEmpty,
              id != SystemVoiceProvider.builtinProviderId,
              !id.hasPrefix(SystemVoiceProvider.builtinProviderId + "/"),
              storedInstanceIds.contains(id) else { return nil }
        return ProviderEditTarget(id: id)
    }

    // [T-picker-cache-first] The rows this render draws, and where they came
    // from. `nil` means "nothing computed yet" — only then does the list show a
    // spinner. A warm cache renders on the FIRST frame, so the sheet is never
    // waiting on the model list.
    // The picker can be destroyed on navigation. Only the buttons and row
    // badges observe this process-wide refresh; list layout stays independent.
    private let checks = PickerChecks.shared
    @State private var recentIDs: [String: String] = [:]
    // One snapshot per sheet, including refreshes and navigation within the sheet.
    @State private var openingRanks: [String: Int] = [:]
    @State private var openingRevision: Int?
    @State private var pickedThisVisit: Set<String> = []
    @State private var sections: [InstanceSection]?
    /// The `configRevision` the current `sections` were built from, so a refresh
    /// that produces identical input can skip re-publishing (and re-rendering).
    @State private var sectionsRevision: UInt?
    @State private var refreshTask: Task<Void, Never>?

    typealias InstanceSection = (instance: ProviderInstance, entries: [ModelEntry])

    /// Process-wide, keyed by the picker's identity (its config) + the store
    /// revision. Reopening the same picker while nothing changed is a cache hit,
    /// which is the common case: the user taps the model button repeatedly.
    @MainActor
    private enum SectionCache {
        static var revision: UInt?
        static var byKey: [String: [InstanceSection]] = [:]

        static func read(key: String, revision current: UInt) -> [InstanceSection]? {
            guard revision == current else { return nil }
            return byKey[key]
        }

        static func write(key: String, revision current: UInt, value: [InstanceSection]) {
            // A revision bump invalidates every key at once — entries computed
            // from older config must never be served.
            if revision != current { byKey.removeAll(); revision = current }
            byKey[key] = value
        }
    }

    /// Distinguishes the pickers that share this view (session picker, group
    /// builder, agent-loop add, voice pickers): each filters the pool
    /// differently, so they cannot share a cache slot.
    private var cacheKey: String {
        let prefs = (config.effectivePreferModality ?? []).map { String(describing: $0) }.sorted().joined(separator: ",")
        let existing = config.existingIds?().sorted().joined(separator: ",") ?? ""
        let hasFilter = config.candidateFilter != nil ? "f" : "-"
        return "\(config.title)|\(config.mode)|\(prefs)|\(hasFilter)|\(existing.hashValue)|\(config.checksProviders)|\(systemVoiceRoster.revision)|\(openingRevision ?? ProviderModelRecency.revision)"
    }

    private var isMulti: Bool { config.mode == .multi || multiSelectToggle }

    // MARK: - Candidate Filtering

    private func matchesPreference(_ modality: ModelModality, prefs: [ModelModality]) -> Bool {
        prefs.contains { modality.isSuperset(of: $0) }
    }

    private var candidateEntries: [ModelEntry] {
        let prefs = config.effectivePreferModality
        var pool = store.modelEntries.filter { entry in
            guard !entry.isHidden else { return false }
            guard store.instance(for: entry.providerInstanceId)?.isEnabled == true else { return false }
            guard let prefs, !prefs.isEmpty else { return true }
            return matchesPreference(entry.model.capabilities.supportedModalities, prefs: prefs)
        }
        if let prefs, !prefs.isEmpty {
            if prefs.contains(where: { $0 == .audioInput }) {
                // Two selectable System ASR models: Online (cloud) leads — higher
                // accuracy + more languages — then Offline (on-device) for
                // privacy/offline. The user picks the trade-off explicitly.
                pool.append(.systemASROnline)
                pool.append(.systemASROffline)
            }
            if prefs.contains(where: { $0 == .audioOutput }) {
                // "System Voice (Auto)" default first, then one row per installed
                // Apple voice (Stage 1). `systemVoiceRoster` is observed so the
                // list rebuilds when the user downloads/removes voice packs.
                pool.append(.systemTTS)
                pool.append(contentsOf: ModelEntry.systemTTSVoiceEntries())
            }
        }
        if let f = config.candidateFilter { pool = pool.filter(f) }
        if let existing = config.existingIds?() { pool = pool.filter { !existing.contains($0.id) } }
        return pool
    }

    private var systemEntries: [ModelEntry] {
        candidateEntries.filter { VoiceProviderResolver.isSystemEntry($0.providerInstanceId) }
    }

    private var regularEntries: [ModelEntry] {
        candidateEntries.filter { !VoiceProviderResolver.isSystemEntry($0.providerInstanceId) }
    }

    /// [T-picker-cache-first] The expensive build (whole-table sort + per-entry
    /// instance lookup + per-section sort). Called ONLY from `loadSections`,
    /// never from `body` — it used to be a computed property that `body` hit
    /// several times per render, re-sorting all ~1100 entries each time.
    private func buildSections() -> [InstanceSection] {
        var result: [(ProviderInstance, [ModelEntry])] = []
        // Edge voices lead the voice-output picker: every built-in Edge voice
        // gets its own row, matching the Edge voice list in Settings ▸ 后台.
        if config.effectivePreferModality?.contains(.audioOutput) == true {
            let edge = EdgeVoiceProvider.pickerEntries()
            if !edge.isEmpty { result.append((EdgeVoiceProvider.providerInstance, edge)) }
        }
        // Built-in System engine FIRST — as its own provider section (Phase C), the
        // same collapsible header treatment as any cloud provider, driven by the
        // synthetic local-only instance rather than a parallel systemSection.
        if !systemEntries.isEmpty {
            result.append((SystemVoiceProvider.providerInstance, systemEntries))
        }
        let grouped = Dictionary(grouping: regularEntries, by: { $0.providerInstanceId })
        var seen = Set<String>()
        // [T-ios-model-picker-provider-order] Walk providerType-major, exactly
        // like ProviderInstancesView's section list, then `store.instances`
        // order WITHIN each type.
        //
        // Both screens already read the same `store.instances` array in the
        // same order — the bug was never a different sort key. The management
        // page renders `ForEach(ProviderType.allCases) { type in
        // store.instances.filter { $0.providerType == type } }`, i.e. it is
        // grouped by protocol ("OpenAI", "Responses API (v3)", …), so the
        // global array's type-interleaving is invisible there. This picker
        // walked the same array FLAT, which exposed that interleaving and made
        // the two orders disagree (user report: management shows
        // RelayA → RelayA-Image → RelayA-Grok …, picker shows DeepSeek → RelayA → Codex CPA
        // → RelayA-Image …).
        //
        // Reordering cannot fix this from the data side: `moveInstances`
        // deliberately permutes only WITHIN a type section and pins every other
        // instance to its existing global slot, so an OpenAI provider can never
        // be dragged past a Responses-API one. Type-major iteration here is
        // what makes the picker reproduce what the user actually arranged.
        for type in ProviderType.allCases {
            for instance in store.instances
            where instance.isEnabled && instance.providerType == type {
                guard !seen.contains(instance.id) else { continue }
                seen.insert(instance.id)
                if let entries = grouped[instance.id], !entries.isEmpty {
                    // [T-model-release-ranking] Order models WITHIN the section
                    // newest-first. This is a different axis from the provider
                    // ordering above and must not be confused with it: provider
                    // sections follow the user's arrangement, models inside a
                    // section follow release date.
                    //
                    // `candidateEntries` comes from `store.modelEntries`, whose
                    // getter applies `sortedEntries` — instance cluster, then
                    // `baseModel.id` ALPHABETICALLY. It does NOT apply
                    // `releaseRankOrder`, so this picker was showing models
                    // alphabetically and silently losing the release ranking
                    // that `visibleEntries(for:)` gives the provider-detail
                    // list. That matters most in the COLLAPSED state, where the
                    // section renders `entries.prefix(1)`: the one model on
                    // screen was the alphabetically-first, which is exactly the
                    // "first entry is a stale/dead model" hazard
                    // T-model-release-ranking exists to prevent (OpenMinis#83 —
                    // the unusable model's 400 renders as an empty reply and
                    // reads as "the app is broken").
                    result.append((instance, ProviderModelRecency.ordered(ProviderConfigStore.sortedByReleaseRank(entries), providerID: instance.id)))
                }
            }
        }
        return result
    }

    // MARK: - Search

    /// [T-picker-search-debounce] How long typing must settle before the list
    /// re-filters. 120ms sits inside the 100-150ms the issue suggests: long
    /// enough that a burst of typing is one pass, short enough to feel
    /// immediate.
    private static let searchDebounce: CompatibilityDelay = .milliseconds(120)

    /// [T-picker-search-cap] Rows rendered for one search.
    ///
    /// A two-letter query against an aggregator can match thousands of models,
    /// and mounting that many rows at once stalls the main thread no matter how
    /// fast the filter is. The cap bounds the WORK, and the footer says the
    /// result was truncated so it never silently looks like "that's all".
    private static let maxSearchResults = 150

    /// Match + rank in one pass. 0 = no match.
    ///
    /// [T-picker-search-relevance] Replaces the old Bool `fuzzyMatch` (GH#272):
    /// filtering alone left results in the provider's default order, so a loose
    /// subsequence hit could outrank an exact one.
    private func matchScore(_ text: String, query: String) -> Int {
        ModelSearchScorer.score(text, query: query)
    }

    private var displaySections: [InstanceSection] {
        guard let sections else { return [] }
        guard !openingRanks.isEmpty else { return sections }
        // Stable sort leaves unranked providers in their configured order.
        return sections.sorted {
            (openingRanks[$0.instance.id] ?? Int.max) < (openingRanks[$1.instance.id] ?? Int.max)
        }
    }

    /// [T-picker-cache-first] Search filtering runs over the CACHED sections, not
    /// over the raw store: it is a cheap substring pass on an already-built list,
    /// and keeping it out of the cache means typing never rebuilds the pool.
    private var filteredEntriesByInstance: [InstanceSection] {
        // Display only: leave the underlying cache, fallback choice and routing intact.
        let base = displaySections
        // [T-picker-search-debounce] Filter on the DEBOUNCED query, not on
        // `searchText` — that is what keeps a keystroke from triggering this
        // whole pass during view evaluation.
        let query = debouncedSearch.lowercased()
        guard !query.isEmpty else {
            // [T-multi-pin-on-open] 置顶只看「本次打开面板时已有的勾选」。
            // 勾选过程中列表不再跳动 —— 刚勾上的模型留在原位，下次进来才
            // 提到各自分组最前面。搜索时保持相关性排序，不做这个前置。
            guard isMulti, !pinnedEntryIds.isEmpty else { return base }
            return base.map { item in
                let pinned = item.entries.filter { pinnedEntryIds.contains($0.id) }
                guard !pinned.isEmpty else { return item }
                let rest = item.entries.filter { !pinnedEntryIds.contains($0.id) }
                return (item.instance, pinned + rest)
            }
        }
        return base.compactMap { item in
            // [T-picker-search-provider-name] A provider-name hit shows the
            // instance's WHOLE model list, mirroring visibleGroups where a
            // group-name hit shows the whole group. Self-hosted instances are
            // the case that made this gap visible: their label is the only
            // memorable name ("host.example.com"), while the model ids underneath
            // are opaque gguf paths that share no substring with it — so
            // searching the provider name found nothing at all.
            if matchScore(item.instance.label, query: query) > 0 { return item }
            // [T-picker-search-relevance] Score once per entry, then sort by it
            // (GH#272). Ties fall back to `releaseRankOrder`, which is the order
            // the list already uses when nothing is being searched — so equal
            // relevance keeps the familiar newest/most-capable-first ordering.
            let scored: [(entry: ModelEntry, score: Int)] = item.entries.compactMap { entry in
                let s = ModelSearchScorer.bestScore(
                    of: [entry.model.displayName, entry.model.id], query: query)
                return s > 0 ? (entry, s) : nil
            }
            guard !scored.isEmpty else { return nil }
            let ranked = scored.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return ProviderConfigStore.releaseRankOrder(a.entry, b.entry)
            }.map(\.entry)
            return (item.instance, ranked)
        }
    }

    /// [T-picker-search-cap] `filteredEntriesByInstance`, truncated to
    /// `maxSearchResults` rows in total (GH#271).
    ///
    /// Applied ACROSS sections rather than per section: a single aggregator
    /// instance holding 7,000 models is the reported case, and a per-section cap
    /// would not bound it at all. Sections are consumed in their existing order,
    /// and because entries inside each one are already relevance-sorted, what
    /// survives truncation is the most relevant part rather than an arbitrary
    /// slice.
    private func capped(_ all: [InstanceSection]) -> [InstanceSection] {
        guard !debouncedSearch.isEmpty else { return all }
        var remaining = Self.maxSearchResults
        var out: [InstanceSection] = []
        for section in all {
            if remaining <= 0 { break }
            if section.entries.count <= remaining {
                out.append(section)
                remaining -= section.entries.count
            } else {
                out.append((section.instance, Array(section.entries.prefix(remaining))))
                remaining = 0
            }
        }
        return out
    }

    // MARK: - Groups

    private var visibleGroups: [ModelGroup] {
        switch config.groupScope {
        case .all:
            let groups = store.modelGroups
            let query = debouncedSearch.lowercased()
            guard !query.isEmpty else { return groups }
            return groups.filter { matchScore($0.name, query: query) > 0 }
        case .single(let groupId):
            guard let gid = groupId, let g = store.group(for: gid) else { return [] }
            let query = debouncedSearch.lowercased()
            guard !query.isEmpty else { return [g] }
            if matchScore(g.name, query: query) > 0 { return [g] }
            let memberMatch = g.memberEntryIds.contains { id in
                store.entry(for: id).map { matchScore($0.model.displayName, query: query) > 0 } ?? false
            }
            return memberMatch ? [g] : []
        case .none:
            return []
        }
    }

    // MARK: - Body

    var body: some View {
        let matched = filteredEntriesByInstance
        let cappedEntriesByInstance = capped(matched)
        let totalSearchMatches = debouncedSearch.isEmpty ? 0 : matched.reduce(0) { $0 + $1.entries.count }
        let groups = visibleGroups
        return List {
            if let note = config.headerNote {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // System now renders through the generic instanceSection loop below
            // (its synthetic instance leads entriesByInstance) — no parallel section.

            if config.showGroups && !groups.isEmpty {
                Section {
                    ForEach(groups) { group in
                        groupRow(group)
                        if expandedGroupIds.contains(group.id) {
                            groupMemberRows(group)
                        }
                    }
                } header: {
                    HStack {
                        Text("Model Groups")
                        Spacer()
                        Button {
                            showGroupsManager = true
                        } label: {
                            Text("Edit")
                                .font(.caption)
                                .textCase(nil)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                    }
                } footer: {
                    if searchText.isEmpty {
                        switch config.groupScope {
                        case .all:
                            Text("Bind this session to a group for automatic fallback or load balancing.")
                        case .single:
                            Text("Pick a group whose audio-capable models drive this direction.")
                        case .none:
                            EmptyView()
                        }
                    }
                }
            }

            if config.showGroups, config.customCombinations != nil {
                customCombinationsSection
            }

            // [T-picker-search-cap] Render the capped list; the footer below
            // says so when matches were truncated.
            if config.checksProviders, let all = sections, !all.isEmpty {
                Section {
                    PickerCheckButton(checks: checks, id: nil) { checks.start(all) }
                }
            }
            ForEach(cappedEntriesByInstance, id: \.instance.id) { item in
                instanceSection(item)
            }
            if !debouncedSearch.isEmpty, totalSearchMatches > Self.maxSearchResults {
                Section {
                    // Format string, not interpolation into the key: an
                    // interpolated key would bake runtime numbers into the
                    // catalog lookup and never resolve.
                    Text(String(format: AppLocalized("Showing the %d best matches of %d. Type more to narrow the search."),
                                Self.maxSearchResults, totalSearchMatches))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }

            // [T-picker-cache-first] Cold path only: no cache yet, first build
            // still running. A warm open never shows this.
            if sections == nil {
                Section {
                    HStack {
                        Spacer()
                        VStack(spacing: 8) {
                            ProgressView()
                            Text("Loading models...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
            } else if groups.isEmpty && cappedEntriesByInstance.isEmpty {
                emptySection
            }

            if config.showCreateGroup {
                Section {
                    Button {
                        showCreateGroupSheet = true
                    } label: {
                        Label("Create group from models…", systemImage: "plus.rectangle.on.folder")
                            .font(.subheadline)
                    }
                }
            }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        // [T-picker-search-debounce] Drive the debounced query (GH#271).
        //
        // Each keystroke cancels the pending task, so a burst of typing runs the
        // filter+sort ONCE instead of once per character. Clearing is applied
        // immediately — waiting 120ms to restore the full list after the user
        // empties the field reads as lag, and restoring it costs nothing since
        // the unsearched path just returns the cached sections.
        .onChange(of: searchText) { newValue in
            searchDebounceTask?.cancel()
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                debouncedSearch = ""
                return
            }
            searchDebounceTask = Task { @MainActor in
                try? await Self.searchDebounce.sleep()
                guard !Task.isCancelled else { return }
                debouncedSearch = trimmed
            }
        }
        .onDisappear {
            searchDebounceTask?.cancel()
            let ids = orderedSelection
            if config.checksProviders, isMulti, !pickedThisVisit.isEmpty {
                let picked = ids.filter { pickedThisVisit.contains($0) }
                ProviderModelRecency.rememberProviders(picked.compactMap { store.entry(for: $0)?.providerInstanceId })
                pickedThisVisit.removeAll()
            }
            config.onClose?(ids)
        }
        .navigationTitle(config.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // [T-picker-cache-first] Cache read is synchronous, so a warm open
            // already has its rows on this first frame; the rebuild is deferred.
            if let seed = config.initialSelection, !seed.isEmpty {
                // 置顶与勾选是两件事：置顶永远按上次的勾选做，勾选只在
                // 「上次是多选态」时才恢复。
                pinnedEntryIds = seed
                if multiSelectEnabled, selectedEntryIds.isEmpty {
                    multiSelectToggle = true
                    selectedEntryIds = seed
                    selectionOrder = config.initialSelectionOrder ?? seed.sorted()
                    selectedComboId = inferredComboId(for: seed)
                }
            }
            if config.checksProviders { checks.prune(store) }
            loadSections()
            seedCollapse()
            if !config.checksProviders { SystemVoiceCatalog.startObservingVoiceChanges() }
        }
        .onDisappear {
            refreshTask?.cancel()
        }
        .onChange(of: sections == nil) { _ in seedCollapse() }
        .onChange(of: store.configRevision) { _ in
            if config.checksProviders { checks.prune(store) }
            loadSections()
        }
        .onChange(of: systemVoiceRoster.revision) { _ in
            sectionsRevision = nil
            loadSections()
        }
        .toolbar { toolbarContent }
        .sheet(isPresented: $showCreateGroupSheet) {
            MinisNavigationStack {
                UnifiedModelPicker(config: createGroupConfig())
            }
        }
        .sheet(isPresented: $showGroupsManager) {
            MinisNavigationStack {
                ModelGroupsView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showGroupsManager = false }
                        }
                    }
            }
        }
        .sheet(item: $editingProvider) { target in
            // [T-picker-provider-edit] The provider's own detail page, on top of
            // the picker (same pattern as the Model Groups "Edit" sheet), so the
            // user returns to the picker with their place kept. Edits land in the
            // store and the picker rebuilds from `configRevision`.
            MinisNavigationStack {
                ProviderInstanceDetailView(instanceId: target.id)
                    .toolbar {
                        // Leading: the detail page's own action owns the trailing slot.
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { editingProvider = nil }
                        }
                    }
            }
        }
        .sheet(item: $quotaDetailProvider) { target in
            // [T-quota-badge-ui] Read-only quota details, on top of the picker.
            QuotaDetailSheet(instanceId: target.id)
                .minisPresentationDetents([.medium, .large])
                .minisPresentationDragIndicator(.visible)
        }
        .sheet(item: $quickTestEntry) { entry in
            // [T-quicktest-stale-session] .id(entry.id) forces a FRESH view
            // identity per model: @StateObject's initial-value closure only
            // evaluates when the identity is first established, and an
            // interactive swipe-dismiss followed by opening another model's
            // test could reuse the previous identity — header showed the new
            // model while TestSession still ran the OLD one.
            ModelQuickTestSheet(entry: entry)
                .id(entry.id)
                .minisPresentationDetents([.medium, .large])
                .minisPresentationDragIndicator(.visible)
        }
    }

    /// Green "Active" capsule for the model a group is currently using. Sits
    /// inline after the model name rather than at the row's trailing edge,
    /// where it took width from the "Provider · model-id" line and made long
    /// ids wrap. `fixedSize` keeps the capsule whole, so a long name wraps
    /// beside it exactly as it did before rather than squeezing it.
    private var activeBadge: some View {
        Text("Active")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.green)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.green.opacity(0.1))
            .clipShape(Capsule())
            .fixedSize()
    }

    /// Compact per-row Quick Test button — opens the SAME ModelQuickTestSheet used
    /// by the provider model list, for a consistent experience everywhere (the
    /// sheet auto-plays audio results, so a voice test speaks on its own). Reused
    /// across cloud rows, group members, and System voices.
    private func quickTestButton(_ entry: ModelEntry) -> some View {
        Button {
            quickTestEntry = entry
        } label: {
            Image(systemName: "bolt.badge.checkmark")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text("Quick Test \(entry.model.displayName)"))
    }

    /// Nested multi-select picker for "Create group from models…". The voice
    /// direction is carried via `explicitPreferModality` (no group exists yet,
    /// so scope inference can't apply) — the System virtual entry unlocks
    /// automatically for the matching direction.
    @MainActor
    private func createGroupConfig() -> ModelPickerConfig {
        let dir = config.createGroupDirection
        let parentConfig = config
        let dismissPicker = dismiss
        return ModelPickerConfig(
            title: "Create Group",
            mode: .multi,
            explicitPreferModality: dir.map { $0 == .input ? [.audioInput] : [.audioOutput] },
            groupScope: .none,
            headerNote: dir?.filterNote,
            onAddMulti: { ids in
                guard !ids.isEmpty else { return }
                let store = ProviderConfigStore.shared
                let name = Self.uniqueGroupName(for: dir, store: store)
                let group = ModelGroup(name: name, memberEntryIds: ids)
                store.addGroup(group)
                if let dir {
                    if dir == .input { store.voiceInputGroupId = group.id }
                    else { store.voiceOutputGroupId = group.id }
                }
                if let firstId = ids.sorted().first {
                    if let entry = store.entry(for: firstId) {
                        parentConfig.onSelect?(entry)
                    } else if VoiceProviderResolver.isSystemEntry(firstId) {
                        parentConfig.onSelect?(dir == .output ? .systemTTS : .systemASR)
                    }
                }
                dismissPicker()
            }
        )
    }

    private static func uniqueGroupName(for dir: VoiceDirection?, store: ProviderConfigStore) -> String {
        let base: String
        switch dir {
        case .input:  base = AppLocalized("Voice Input", comment: "Default voice input group name")
        case .output: base = AppLocalized("Voice Output", comment: "Default voice output group name")
        case nil:     base = AppLocalized("New Group", comment: "Default group name")
        }
        let existing = Set(store.modelGroups.map(\.name))
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            if isMulti {
                // [T-picker-cancel-vs-done] 取消 / 完成 两个出口：
                // 完成 = 确认这次勾选并关闭（onDisappear 的 onClose 记录当前值）。
                // 取消 = 放弃这次勾选：先把勾选恢复成「打开面板时」的样子再关，
                // onClose 记录的仍是原来的值，等于什么都没改。
                HStack(spacing: 14) {
                    Button("Cancel") {
                        pickedThisVisit.removeAll()
                        selectedEntryIds = pinnedEntryIds
                        selectionOrder = config.initialSelectionOrder ?? pinnedEntryIds.sorted()
                        selectedComboId = nil
                        dismiss()
                    }
                    Button("Done") { dismiss() }
                }
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            // [T-multi-toggle-always] 开关在多选模式下也必须在 —— 之前它只在
            // 单选分支里渲染，一切到多选右上角只剩「添加(N)」，没有任何入口能
            // 关回去，用户只能关掉面板重开。现在开关常驻，多选时和「添加」并排。
            HStack(spacing: 10) {
                // 显示值取自 isMulti：.multi 模式下开关必须是「开」，
                // 否则列表在勾选态而开关显示关，拨一下会把勾选清掉。
                Toggle(isOn: Binding(
                    get: { isMulti },
                    set: { on in
                        guard config.mode == .single else { return }
                        multiSelectToggle = on
                        applyMultiToggle(on)
                    }
                )) {
                    Text("多选")
                        .font(.caption)
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .fixedSize()
                .disabled(config.mode == .multi)
                .accessibilityLabel("多选：勾选多个模型临时用于本会话")
                .onChange(of: multiSelectToggle) { on in
                    // 只是切换勾选模式，不再弹建组页。勾中的模型由 Add 一次性
                    // 交给 onAddMulti，不落成任何分组。
                    applyMultiToggle(on)
                }
                // [T-combo-add-gate] 只有「勾了两个以上、且当前不是在用某条
                // 自定义组合」才出现 Add。只勾一个时 Add 没有意义（等于直接
                // 选它），这时给 Done；正在用组合时组合本身已经生效，也不需要
                // 再「添加」一次。勾 0 个同样只剩 Done + 开关。
                if isMulti, selectedComboId == nil, selectedEntryIds.count >= 2 {
                    Button("Add (\(selectedEntryIds.count))") {
                        config.onAddMulti?(orderedSelection)
                        dismiss()
                    }
                    .font(.body.weight(.semibold))
                } else {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// A stable "which System row" key from an entry/selection id: the specific
    /// voice id, the ASR online/offline variant, or "" for the bare sentinel / auto
    /// default. Lets exactly ONE System row show selected in the generic entryRow.
    private static func systemRowKey(_ id: String?) -> String {
        guard let id else { return "" }
        if let v = VoiceProviderResolver.selectedSystemVoiceId(id) { return v }
        if id.hasSuffix("/system-asr-online")  { return "asr-online" }
        if id.hasSuffix("/system-asr-offline") { return "asr-offline" }
        return ""   // bare sentinel / auto default
    }

    // MARK: - Combo selection

    /// 当前这串勾选对应的组合 id。只有「勾选集合与某条组合的 entryIds 完全
    /// 一致」才算选中该组合；只勾了一个模型时一律返回 nil —— 那时用户要的是
    /// 「就用这一个」，不是「复用某条组合里的一员」。
    /// 勾选按点击顺序；任何路径漏记的补在末尾，保证不丢模型。
    private var orderedSelection: [String] {
        var result = selectionOrder.filter { selectedEntryIds.contains($0) }
        let seen = Set(result)
        result.append(contentsOf: selectedEntryIds.subtracting(seen).sorted())
        return result
    }

    private func inferredComboId(for ids: Set<String>) -> String? {
        guard ids.count > 1 else { return nil }
        let combos = config.customCombinations?() ?? []
        let sorted = ids.sorted()
        return combos.first { $0.entryIds.sorted() == sorted }?.id
    }

    // MARK: - Custom Combinations

    /// 分组下方的「自定义组合」区块：多选勾出来的模型链，最多 5 条，新在前。
    @ViewBuilder
    private var customCombinationsSection: some View {
        let combos = config.customCombinations?() ?? []
        let slotPending = config.customSlotPending?() ?? false
        if !combos.isEmpty || slotPending {
            Section {
                ForEach(combos) { combo in
                    customCombinationCard(combo)
                }
                // 只有满 5 条才给「新增」：不满时退出自动生成，用不上占位。
                if combos.filter({ !$0.isGlobal && !$0.entryIds.isEmpty }).count >= 5 {
                    Button {
                        config.onAddCustomSlot?()
                    } label: {
                        Label(slotPending ? "空组合已就位" : "新增空组合",
                              systemImage: slotPending ? "checkmark.circle" : "plus.circle")
                            .font(.subheadline)
                    }
                    .disabled(slotPending)
                }
            } header: {
                HStack {
                    Text("自定义组合")
                    Spacer()
                    Text("\(combos.filter { !$0.isGlobal }.count)/5")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                if slotPending {
                    Text("退出模型列表时，这次勾选的模型会填进这个空组合。")
                } else if combos.isEmpty {
                    Text("打开多选、勾几个模型，退出后自动生成一条组合。")
                }
            }
        }
    }

    @ViewBuilder
    private func customCombinationCard(_ combo: CustomModelCombination) -> some View {
        let selected = selectedComboId == combo.id
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // [T-combo-tap-region] 可点区只包「勾选圈 + 名字 + 数量」。
                // 之前整行套 contentShape + onTapGesture，改名框旁的「完成」
                // 按钮点下去会冒泡成「勾选这条组合」，重命名根本提交不了。
                HStack(spacing: 8) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(selected ? Color.accentColor : Color(UIColor.tertiaryLabel))
                    if renamingComboId == combo.id {
                        TextField("组合名称", text: $renameDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.subheadline)
                            .onSubmit { commitComboRename(combo.id) }
                    } else {
                        Text(combo.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color(UIColor.label))
                        Text("\(combo.entryIds.count) 个模型")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    // 改名进行中整行不响应，避免点到输入框/完成按钮时误选组合。
                    guard renamingComboId == nil else { return }
                    guard config.mode == .single else { return }
                    if selectedComboId == combo.id {
                        selectedComboId = nil
                        selectedEntryIds = []
                        selectionOrder = []
                        return
                    }
                    // [T-combo-single-entry] 单模型组合等于「直接选这一个模型」，
                    // 要走真正的选择，而不是把它勾上又不点亮组合。
                    if combo.entryIds.count == 1,
                       let eid = combo.entryIds.first,
                       let e = store.entry(for: eid) {
                        config.onSelect?(e)
                        dismissIfNeeded()
                        return
                    }
                    multiSelectToggle = true
                    pickedThisVisit.removeAll()
                    selectedEntryIds = Set(combo.entryIds)
                    selectionOrder = combo.entryIds
                    selectedComboId = combo.id
                }
                // [T-combo-rename-done] 「完成」必须留在可点区之外。
                // 父视图的 onTapGesture 优先级高于子视图 Button —— 放在
                // 上面那个 HStack 里，点下去只会被手势吞掉（上一版收窄
                // 可点区时漏了这一步，按钮仍然点不动）。
                if renamingComboId == combo.id {
                    Button("完成") { commitComboRename(combo.id) }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if expandedComboIds.contains(combo.id) { expandedComboIds.remove(combo.id) }
                        else { expandedComboIds.insert(combo.id) }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expandedComboIds.contains(combo.id) ? 180 : 0))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Toggle(isOn: Binding(
                    get: { combo.isGlobal },
                    set: { on in config.onSetCustomCombinationGlobal?(combo.id, on) }
                )) {
                    Text("全局")
                        .font(.caption2)
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .scaleEffect(0.7)
                .accessibilityLabel("全局：让所有会话都能用这条组合")
                // [T-combo-rename-button] 明确的改名入口。之前只有长按标题，
                // 没有任何提示，等于藏起来了。
                Button {
                    renamingComboId = combo.id
                    renameDraft = combo.name
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重命名这条组合")
                Button(role: .destructive) {
                    config.onRemoveCustomCombination?(combo.id)
                    if selectedComboId == combo.id { selectedComboId = nil }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .onLongPressGesture {
                guard config.mode == .single else { return }
                renamingComboId = combo.id
                renameDraft = combo.name
            }

            if expandedComboIds.contains(combo.id) {
                comboProviderRows(combo)
            }
        }
    }

    /// 展开后按服务商分组：先服务商名，再缩进的模型名。
    @ViewBuilder
    private func comboProviderRows(_ combo: CustomModelCombination) -> some View {
        let grouped = Dictionary(grouping: combo.entryIds, by: { id in
            store.entry(for: id)?.providerInstanceId ?? ""
        })
        ForEach(grouped.keys.sorted(), id: \.self) { instanceId in
            VStack(alignment: .leading, spacing: 2) {
                Text(store.instance(for: instanceId)?.label ?? "未知服务商")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(grouped[instanceId] ?? [], id: \.self) { entryId in
                    Text("  " + (store.entry(for: entryId)?.model.displayName ?? entryId))
                        .font(.caption)
                        .foregroundStyle(Color(UIColor.label))
                }
            }
            .padding(.leading, 28)
        }
    }

    private func commitComboRename(_ id: String) {
        config.onRenameCustomCombination?(id, renameDraft)
        renamingComboId = nil
    }

    // MARK: - Group Row

    @ViewBuilder
    private func groupRow(_ group: ModelGroup) -> some View {
        let isSelected = isGroupSelected(group)

        HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .foregroundStyle(isSelected ? Color.accentColor : Color(UIColor.tertiaryLabel))
            Image(systemName: "square.stack.3d.up.fill")
                .font(.caption).foregroundStyle(.blue)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(UIColor.label))
                    strategyBadge(group.strategy)
                }
                groupSubtitle(group)
            }

            Spacer()

            if case .all = config.groupScope,
               store.defaultPrimaryGroupId == group.id {
                // [T-default-badge-short] Own key, not the shared "Default":
                // the capsule needs the shortest idiomatic form ("Predet.",
                // "По умолч."), while the settings rows reusing "Default" keep
                // the full word. One line, never squeezed: a long translation
                // narrows the group name beside it instead of wrapping here.
                Text("Default (badge)", comment: "Short tag on the default model group in the model picker; keep it as short as possible")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.blue.opacity(0.1))
                    .clipShape(Capsule())
                    .fixedSize()
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expandedGroupIds.contains(group.id) {
                        _ = expandedGroupIds.remove(group.id)
                    } else {
                        expandedGroupIds.insert(group.id)
                    }
                }
            } label: {
                Image(systemName: expandedGroupIds.contains(group.id) ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color(UIColor.tertiarySystemFill))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // [T-multi-group-toggle] 多选里分组是可勾选的一项：
            // - 已勾 → 取消勾选，同时清掉模型勾选，等于这次什么都没选；
            //   收起面板会走 onClose([])，按「没有选择模型」的默认逻辑处理。
            // - 未勾 → 勾选，并清掉具体模型的勾选（分组和模型二选一）。
            if isMulti {
                if isSelected {
                    selectedEntryIds = []
                    selectionOrder = []
                    selectedComboId = nil
                    config.onClearGroup?()
                } else {
                    selectedEntryIds = []
                    selectionOrder = []
                    selectedComboId = nil
                    config.onSelectGroup?(group)
                }
                return
            }
            config.onSelectGroup?(group)
            dismissIfNeeded()
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = "group:\(group.id)"
                MinisToast.show(AppLocalized("Copied: \(group.name)"))
            } label: {
                Label(AppLocalized("Copy Shortcut Model ID"), systemImage: "link")
            }
        }
    }

    private func isGroupSelected(_ group: ModelGroup) -> Bool {
        config.currentGroupId?() == group.id
    }

    @ViewBuilder
    private func groupSubtitle(_ group: ModelGroup) -> some View {
        if group.memberEntryIds.isEmpty {
            Text(AppLocalized("No models"))
                .font(.caption)
                .foregroundStyle(.tertiary)
        } else if isGroupSelected(group),
                  let eid = config.currentEntryId?(),
                  let entry = store.entry(for: eid) {
            Text("→ \(entry.model.displayName)")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            let available = availableMemberEntryIds(group).count
            let total = group.memberEntryIds.count
            if available == total {
                Text(AppLocalized("\(total) models"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if available == 0 {
                Text(AppLocalized("\(total) models · all unavailable"))
                    .font(.caption)
                    .foregroundStyle(.red.opacity(0.7))
            } else {
                Text(AppLocalized("\(available)/\(total) available"))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func strategyBadge(_ strategy: RoutingStrategy) -> some View {
        HStack(spacing: 2) {
            Image(systemName: strategy == .fallback ? "arrow.down.circle" : "arrow.triangle.branch")
                .font(.system(size: 8))
            Text(strategy == .fallback ? "FB" : "LB")
                .font(.system(size: 9, weight: .medium, design: .rounded))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(Color(UIColor.quaternarySystemFill))
        .clipShape(Capsule())
    }

    private func availableMemberEntryIds(_ group: ModelGroup) -> [String] {
        group.memberEntryIds.filter { memberUnavailableReason($0) == nil }
    }

    private func memberUnavailableReason(_ entryId: String) -> String? {
        // Resolve the entry — real store entry, or a virtual built-in (System)
        // entry. A model that needs no credential (offline built-in) is always
        // available, so it short-circuits BEFORE the instance/credential checks.
        // This is property-driven: no "is this System?" branch here.
        guard let entry = store.entry(for: entryId) ?? Self.systemEntry(for: entryId) else {
            return AppLocalized("Model not found")
        }
        if !entry.displayTraits.requiresCredential { return nil }
        if entry.isHidden { return AppLocalized("Hidden") }
        // [T-model-absence-grace] The provider has stopped listing this model.
        // The entry is retained (with its overrides) through the grace window,
        // but routing must not pick it in the meantime — a request would go to a
        // model the endpoint no longer serves. Reported like "Hidden" so group
        // fallback skips it and the row explains itself, rather than the entry
        // disappearing and taking the user's settings with it.
        if entry.isUnavailableFromProvider { return AppLocalized("Not listed by provider") }
        guard let instance = store.instance(for: entry.providerInstanceId) else {
            return AppLocalized("Provider not found")
        }
        if !instance.isEnabled { return AppLocalized("Provider disabled") }
        if !instance.hasAnyCredential { return AppLocalized("Not signed in") }
        return nil
    }

    /// Maps an entry id that refers to the built-in System engine to the matching
    /// virtual entry, nil for regular ids. Order matters:
    ///   1. A SPECIFIC voice id ("…/com.apple.voice.…") → a real per-voice entry
    ///      carrying that voice's localized display name (so a group lists e.g.
    ///      "Samantha (English, Female voice)", NOT the generic "System Voice").
    ///   2. The TTS auto default ("…/output" / "…/system-tts") → .systemTTS.
    ///   3. The ASR Online/Offline variants ("…/system-asr-online|offline").
    ///   4. Everything else (bare sentinel, "…/system-asr", "…/input") → .systemASR.
    @MainActor
    static func systemEntry(for id: String) -> ModelEntry? {
        guard VoiceProviderResolver.isSystemEntry(id) else { return nil }
        if let voiceId = VoiceProviderResolver.selectedSystemVoiceId(id) {
            // The voice IS a TTS voice member. If it's currently installed, use its
            // rich localized name; if NOT installed on this device (e.g. a synced
            // group picked a voice this device doesn't have), still render it as a
            // TTS entry with a name derived from the identifier — never fall through
            // to the generic ASR row (which showed the wrong "System Speech
            // Recognition" + mic icon for uninstalled voices).
            let name: String
            if let voice = AVSpeechSynthesisVoice(identifier: voiceId) {
                name = SystemVoiceCatalog.displayName(for: voice)
            } else {
                // Not installed on this device (e.g. a synced group named a voice
                // this device lacks). Derive "Tingting (zh-CN) · not installed" from
                // the identifier "com.apple.voice.super-compact.zh-CN.Tingting".
                let parts = voiceId.split(separator: ".").map(String.init)
                let leaf = parts.last ?? voiceId
                let lang = parts.count >= 2 ? parts[parts.count - 2] : ""
                let notInstalled = AppLocalized("not installed", comment: "voice pack not downloaded")
                name = lang.isEmpty ? "\(leaf) · \(notInstalled)" : "\(leaf) (\(lang)) · \(notInstalled)"
            }
            return ModelEntry(
                providerInstanceId: SystemVoiceProvider.builtinProviderId,
                model: LLMModel(
                    id: voiceId,
                    displayName: name,
                    provider: SystemVoiceProvider.builtinProviderId,
                    modalityOverride: [.audioOutput]),
                isHidden: true)
        }
        if id.hasSuffix("/output") || id.hasSuffix("/system-tts") { return .systemTTS }
        if id.hasSuffix("/system-asr-online") { return .systemASROnline }
        if id.hasSuffix("/system-asr-offline") { return .systemASROffline }
        return .systemASR
    }

    /// Instance variant that resolves a bare sentinel by the picker's own
    /// modality preference (TTS context → System Voice).
    private func systemVirtualEntry(forMemberId id: String) -> ModelEntry {
        // A specific voice id → its real per-voice entry (localized voice name).
        if VoiceProviderResolver.selectedSystemVoiceId(id) != nil,
           let e = Self.systemEntry(for: id) { return e }
        if id.hasSuffix("/output") || id.hasSuffix("/system-tts") { return .systemTTS }
        if id.hasSuffix("/input") || id.hasSuffix("/system-asr") { return .systemASR }
        // Bare sentinel — pick by the picker's modality preference.
        if config.effectivePreferModality?.contains(where: { $0 == .audioOutput }) == true {
            return .systemTTS
        }
        return .systemASR
    }

    @ViewBuilder
    private func groupMemberRows(_ group: ModelGroup) -> some View {
        if group.memberEntryIds.isEmpty {
            Text("No models in this group")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 30)
                .padding(.vertical, 4)
        } else {
            ForEach(group.memberEntryIds, id: \.self) { entryId in
                // System member ids never resolve via store.entry — in a voice
                // context (audio preference active) render the virtual System
                // entry (selectable) instead of "Model not found". In non-voice
                // contexts (e.g. the session picker listing a voice group) fall
                // through to the unavailable row so System can't be bound as a
                // chat model.
                if VoiceProviderResolver.isSystemEntry(entryId), config.effectivePreferModality != nil {
                    expandedEntryRow(systemVirtualEntry(forMemberId: entryId), parentGroup: group)
                        .padding(.leading, 30)
                } else if let reason = memberUnavailableReason(entryId) {
                    unavailableMemberRow(entryId: entryId, reason: reason, group: group)
                        .padding(.leading, 30)
                } else if let entry = store.entry(for: entryId) {
                    expandedEntryRow(entry, parentGroup: group)
                        .padding(.leading, 30)
                }
            }
        }
    }

    @ViewBuilder
    private func expandedEntryRow(_ entry: ModelEntry, parentGroup: ModelGroup) -> some View {
        let isSystem = VoiceProviderResolver.isSystemEntry(entry.providerInstanceId)
        let isActive = (config.currentGroupId?() == parentGroup.id && config.currentEntryId?() == entry.id)
            || (isSystem && VoiceProviderResolver.isSystemEntry(config.currentEntryId?()))
        let disabled = config.isDisabled?(entry) ?? false

        HStack(spacing: 10) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17))
                .foregroundStyle(isActive ? Color.accentColor : Color(UIColor.quaternaryLabel))

            providerDot(entry.model.provider)
                .opacity(disabled ? 0.4 : 1)

            VStack(alignment: .leading, spacing: 1) {
                // [T-model-row-premature-wrap] Name + tags on ONE line whenever
                // they fit; otherwise the name keeps the full width and the tags
                // move to their own line. A plain HStack instead wrapped the NAME
                // to make room for the fixed-size tags ("Claude / Sonnet 5 [pill]
                // [Active]"), and a wrapped text is only as wide as its longest
                // line, which left the unused space on the right.
                if #available(iOS 16.0, *) {
                    ViewThatFits(in: .horizontal) {
                    HStack(alignment: .quotaCapCenter, spacing: 4) {
                        memberRowName(entry, disabled: disabled)
                            .fixedSize(horizontal: true, vertical: false)
                        memberRowTags(entry, isSystem: isSystem, isActive: isActive, disabled: disabled)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        memberRowName(entry, disabled: disabled)
                        HStack(alignment: .center, spacing: 4) {
                            memberRowTags(entry, isSystem: isSystem, isActive: isActive, disabled: disabled)
                        }
                    }
                }
                } else {
                VStack(alignment: .leading, spacing: 2) {
                    memberRowName(entry, disabled: disabled)
                    HStack(alignment: .center, spacing: 4) {
                        memberRowTags(entry, isSystem: isSystem, isActive: isActive, disabled: disabled)
                    }
                }
                }
                HStack(spacing: 4) {
                    if let instanceLabel = store.instance(for: entry.providerInstanceId)?.label {
                        Text(instanceLabel)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text(entry.model.id)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            // [T-model-row-premature-wrap] The column takes the free width
            // itself. A bare Spacer() here cost its minimum length plus one
            // more 10 pt stack gap even with nothing to push apart, which
            // wrapped the name and the provider · id line early.
            .frame(maxWidth: .infinity, alignment: .leading)

            quickTestButton(entry)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !disabled else { return }
            if let inGroup = config.onSelectInGroup {
                inGroup(entry, parentGroup)
            } else {
                config.onSelect?(entry)
            }
            dismissIfNeeded()
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = "entry:\(entry.compositeKey)"
                MinisToast.show(AppLocalized("Copied: \(entry.model.displayName)"))
            } label: {
                Label(AppLocalized("Copy Shortcut Model ID"), systemImage: "link")
            }
        }
    }

    /// Model name on a group member row.
    private func memberRowName(_ entry: ModelEntry, disabled: Bool) -> some View {
        Text(entry.model.displayName)
            .font(.subheadline)
            .foregroundStyle(disabled ? Color(UIColor.tertiaryLabel) : Color(UIColor.label))
            .alignmentGuide(.quotaCapCenter) { $0.quotaCapCenter }
    }

    /// Tags after a group member's name: quota pill, Active badge, "unavailable".
    @ViewBuilder
    private func memberRowTags(_ entry: ModelEntry, isSystem: Bool, isActive: Bool, disabled: Bool) -> some View {
        // [T-quota-group-member-pill] Group rows have no provider header, so the
        // model's (or its account's) quota sits right after the name, before the
        // Active badge; tap → quota sheet.
        if !isSystem {
            ModelQuotaMemberPill(instanceId: entry.providerInstanceId, watchOnAppearance: !config.checksProviders,
                                 modelId: entry.baseModel.id) {
                quotaDetailProvider = ProviderEditTarget(id: entry.providerInstanceId)
            }
        }
        if isActive {
            activeBadge
        }
        if disabled {
            Text("unavailable", comment: "Modality-incompatible model tag")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.orange)
        }
    }

    /// [T-ios-picker-prune-dangling-member] True when this member refers to an
    /// entry that no longer exists at all — the "Model not found" case, where
    /// the row can only render the bare id because there is nothing to resolve.
    ///
    /// Deliberately narrower than "unavailable". The other reasons
    /// (Hidden / Provider disabled / Not signed in / Provider not found) all
    /// describe a member whose entry is still present and whose row will come
    /// back the moment the user signs in or re-enables the provider; offering
    /// to delete those would turn a transient state into permanent config loss.
    /// Only a member with no entry behind it is safe to offer for removal.
    private func isDanglingMember(_ entryId: String) -> Bool {
        store.entry(for: entryId) == nil && Self.systemEntry(for: entryId) == nil
    }

    /// Drop one dangling member from a group.
    ///
    /// Routed through `store.updateGroup`, which diffs the prior member list
    /// against the new one and stamps `removedMembers[id] = now`. That
    /// tombstone is what makes the removal survive the inbound union-merge on
    /// other devices — mutating `memberEntryIds` in place without it would let
    /// the next sync from a peer resurrect the row.
    private func removeDanglingMember(_ entryId: String, from group: ModelGroup) {
        guard var fresh = store.group(for: group.id) else { return }
        guard fresh.memberEntryIds.contains(entryId) else { return }
        fresh.memberEntryIds.removeAll { $0 == entryId }
        store.updateGroup(fresh, orderReason: "user-delete")
        MinisToast.show(AppLocalized("Removed from group"))
    }

    @ViewBuilder
    private func unavailableMemberRow(entryId: String, reason: String, group: ModelGroup) -> some View {
        let entry = store.entry(for: entryId)
        HStack(spacing: 10) {
            Image(systemName: "circle")
                .font(.system(size: 17))
                .foregroundStyle(Color(UIColor.quaternaryLabel))

            if let entry {
                providerDot(entry.model.provider)
                    .opacity(0.4)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.model.displayName)
                        .font(.subheadline)
                        .foregroundStyle(Color(UIColor.tertiaryLabel))
                    HStack(spacing: 4) {
                        if let instanceLabel = store.instance(for: entry.providerInstanceId)?.label {
                            Text(instanceLabel)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.tertiary)
                        }
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.quaternary)
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.red.opacity(0.7))
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entryId.components(separatedBy: "/").last ?? entryId)
                        .font(.subheadline)
                        .foregroundStyle(Color(UIColor.tertiaryLabel))
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.red.opacity(0.7))
                }
            }

            Spacer()

            // [T-ios-picker-prune-dangling-member] A one-tap prune for members
            // whose entry is gone. The loader deliberately PRESERVES unresolved
            // UUID members (a member missing from the store may just be a
            // sync gap, not a stale id), so the app cannot prune these on its
            // own — which leaves the user looking at rows of raw UUIDs with no
            // way to clear them. This button is that way.
            //
            // Only for genuinely dangling members: see `isDanglingMember`.
            if isDanglingMember(entryId) {
                Button {
                    removeDanglingMember(entryId, from: group)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.red.opacity(0.8))
                }
                // The row sits inside a tappable list; without this the button's
                // tap would also fall through to the row behind it.
                .buttonStyle(.borderless)
                .accessibilityLabel(AppLocalized("Remove from group"))
            }
        }
    }

    // MARK: - Instance Section

    @ViewBuilder
    private func instanceSection(_ item: (instance: ProviderInstance, entries: [ModelEntry])) -> some View {
        let isCollapsed = searchText.isEmpty && collapsedInstanceIds.contains(item.instance.id)
        // When collapsed, surface the currently-selected entry (if it lives in
        // this section) rather than blindly the first — so the active model stays
        // visible with its checkmark even while the section is folded.
        let collapsedEntry: [ModelEntry] = {
            guard isCollapsed else { return [] }
            if let lastID = recentIDs[item.instance.id],
               let last = item.entries.first(where: { $0.id == lastID }) { return [last] }
            if !isMulti, config.currentGroupId?() == nil, let eid = config.currentEntryId?() {
                // System selection may be the bare sentinel — match by row key.
                if VoiceProviderResolver.isSystemEntry(item.instance.id),
                   let sel = item.entries.first(where: { Self.systemRowKey($0.id) == Self.systemRowKey(eid) }) {
                    return [sel]
                }
                if (!config.checksProviders || eid.hasPrefix(item.instance.id + "/")),
                   let selected = item.entries.first(where: { $0.id == eid }) {
                    return [selected]
                }
            }
            return Array(item.entries.prefix(1))
        }()
        let visibleEntries = isCollapsed ? collapsedEntry : item.entries
        Section {
            ForEach(visibleEntries) { entry in
                entryRow(entry)
            }
            if isCollapsed && item.entries.count > 1 {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        _ = collapsedInstanceIds.remove(item.instance.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .medium))
                        Text(AppLocalized("Show \(item.entries.count) models"))
                            .font(.caption)
                    }
                    .foregroundStyle(.tint)
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                if config.checksProviders {
                    PickerCheckButton(checks: checks, id: item.instance.id) {
                        guard let full = sections?.first(where: { $0.instance.id == item.instance.id }) else { return }
                        checks.start([full])
                    }
                }
                HStack(spacing: 8) {
                    // [T-picker-provider-edit] A long provider name truncates rather
                    // than pushing the two fixed-size buttons off the row.
                    Text(item.instance.label)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    // [T-provider-quota P2] The account's balance / quota, the only
                    // place a shared pool is shown in the picker. Empty without data.
                    QuotaSectionHeaderBadge(instanceId: item.instance.id, watchOnAppearance: !config.checksProviders) {
                        quotaDetailProvider = ProviderEditTarget(id: item.instance.id)
                    }
                    Spacer(minLength: 8)
                    if let target = Self.providerEditTarget(forSectionInstanceId: item.instance.id,
                                                            storedInstanceIds: store.instances.map(\.id)) {
                        // [T-picker-provider-edit] Edit sits LEFT of the chevron and is
                        // its own plain button, so a tap here never folds the section.
                        // [T-picker-provider-edit-text] Styled exactly like the Model
                        // Groups header's "Edit" link (caption text, tint, plain) so
                        // the page has one edit idiom; the spoken label still names
                        // the provider. One line and fixedSize, so a long provider
                        // name truncates instead of wrapping or hiding it.
                        Button {
                            editingProvider = target
                        } label: {
                            Text("Edit")
                                .font(.caption)
                                .textCase(nil)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .fixedSize()
                        .accessibilityLabel(Text("Edit \(item.instance.label)"))
                    }
                    if searchText.isEmpty && item.entries.count > 1 {
                        let collapsed = collapsedInstanceIds.contains(item.instance.id)
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if collapsed {
                                    _ = collapsedInstanceIds.remove(item.instance.id)
                                } else {
                                    collapsedInstanceIds.insert(item.instance.id)
                                }
                            }
                        } label: {
                            Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .background(Color(UIColor.tertiarySystemFill))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .textCase(nil)
                    }
                }
            }
        } footer: {
            // Slight breathing room between the pinned Edge voices and the
            // System / cloud model sections below.
            if item.instance.id == EdgeVoiceProvider.builtinProviderId {
                Color.clear.frame(height: 10)
            }
        }
    }

    // MARK: - Entry Row

    private func entryRow(_ entry: ModelEntry) -> some View {
        let disabled = config.isDisabled?(entry) ?? false
        let traits = entry.displayTraits
        let isSelected: Bool = {
            if isMulti { return selectedEntryIds.contains(entry.id) }
            guard config.currentGroupId?() == nil, let eid = config.currentEntryId?() else { return false }
            // Built-in System entries select by their row key (voice / asr-online|
            // offline / auto), since the stored selection may be the bare sentinel;
            // regular entries match by exact id.
            if VoiceProviderResolver.isSystemEntry(entry.providerInstanceId) {
                return VoiceProviderResolver.isSystemEntry(eid)
                    && Self.systemRowKey(eid) == Self.systemRowKey(entry.id)
            }
            return eid == entry.id
        }()

        // Tap-gesture pattern (not a Button wrapper) so the trailing Quick Test
        // Button nests correctly — a Button inside a Button's label doesn't route
        // taps in SwiftUI.
        return HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? Color.accentColor : Color(UIColor.tertiaryLabel))

                Image(systemName: traits.iconSymbol)
                    .font(.system(size: 11))
                    .foregroundStyle(traits.tint)
                    .frame(width: 14)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(entry.model.displayName)
                            .font(.subheadline)
                            .foregroundStyle(disabled ? Color(UIColor.tertiaryLabel) : Color(UIColor.label))
                        if !isMulti, config.currentGroupId?() != nil,
                           config.currentEntryId?() == entry.id {
                            activeBadge
                        }
                    }
                    if config.checksProviders {
                        PickerModelStatus(checks: checks, entry: entry)
                    }
                    // [T-model-row-premature-wrap] The id line has the same trap as
                    // the group rows' name line: in one HStack the fixed-width tags
                    // keep their width and the id wraps into the rest, only as wide
                    // as its longest line ("mimo-v2.6-" / "pro-ultraspeed" in 91 pt
                    // of a 245 pt column). One line when it all fits; otherwise the
                    // id keeps the full width and the tags drop below it.
                    let badges = traits.subtitle == nil ? modalityBadges(entry.model) : []
                    if #available(iOS 16.0, *) {
                        ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            entryRowSubtitle(entry, traits: traits)
                                .fixedSize(horizontal: true, vertical: false)
                            if !badges.isEmpty {
                                Text("·")
                                    .font(.caption2)
                                    .foregroundStyle(.quaternary)
                            }
                            entryRowTags(badges, disabled: disabled)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            entryRowSubtitle(entry, traits: traits)
                            if !badges.isEmpty || disabled {
                                HStack(spacing: 4) {
                                    entryRowTags(badges, disabled: disabled)
                                }
                            }
                        }
                    }
                    } else {
                    VStack(alignment: .leading, spacing: 2) {
                        entryRowSubtitle(entry, traits: traits)
                        if !badges.isEmpty || disabled {
                            HStack(spacing: 4) {
                                entryRowTags(badges, disabled: disabled)
                            }
                        }
                    }
                    }
                }
                // [T-model-row-premature-wrap] Same fix as the group rows: the
                // column takes the free width instead of a Spacer.
                .frame(maxWidth: .infinity, alignment: .leading)

                quickTestButton(entry)
        }
        .opacity(disabled ? 0.6 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !disabled else { return }
            if isMulti {
                toggleSelection(entry.id)
            } else {
                config.onSelect?(entry)
                dismissIfNeeded()
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = "entry:\(entry.compositeKey)"
                MinisToast.show(AppLocalized("Copied: \(entry.model.displayName)"))
            } label: {
                Label(AppLocalized("Copy Shortcut Model ID"), systemImage: "link")
            }
        }
    }

    /// Quota hint + the subtitle (built-ins) or raw model id (cloud models).
    @ViewBuilder
    private func entryRowSubtitle(_ entry: ModelEntry, traits: ModelDisplayTraits) -> some View {
        HStack(spacing: 4) {
            // [T-provider-quota P2] Only a warning on a pool bound to
            // THIS model; the shared account is on the section header.
            ModelQuotaHintView(instanceId: entry.providerInstanceId,
                               modelId: entry.baseModel.id)
            // Subtitle from traits (e.g. "iOS built-in, works offline")
            // for built-ins; the raw model id for cloud models.
            Text(traits.subtitle ?? entry.model.id)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    /// Modality tags and the "unavailable" tag, as HStack children.
    @ViewBuilder
    private func entryRowTags(_ badges: [String], disabled: Bool) -> some View {
        ForEach(badges, id: \.self) { badge in
            Text(badge)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color(UIColor.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        if disabled {
            Text("unavailable", comment: "Modality-incompatible model tag")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.orange)
        }
    }

    // MARK: - Empty State

    private var emptySection: some View {
        Section {
            VStack(spacing: 8) {
                Image(systemName: searchText.isEmpty ? "cpu" : "magnifyingglass")
                    .font(.system(size: 28))
                    .foregroundStyle(.quaternary)
                Text(searchText.isEmpty ? "No models available" : "No results")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(searchText.isEmpty
                     ? "Configure providers in Settings to see models here."
                     : "Try a different search term.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Helpers

    private func dismissIfNeeded() {
        if config.dismissOnSelect { dismiss() }
    }

    @ViewBuilder
    private func providerDot(_ provider: String) -> some View {
        Circle()
            .fill(providerColor(provider))
            .frame(width: 6, height: 6)
    }

    private func providerColor(_ provider: String) -> Color {
        ModelEntry.providerTint(provider)
    }

    private func modalityBadges(_ model: LLMModel) -> [String] {
        let m = model.capabilities.supportedModalities
        var badges: [String] = []
        if m.contains(.imageInput)  { badges.append("img") }
        if m.contains(.audioInput)  { badges.append("audio") }
        if m.contains(.videoInput)  { badges.append("video") }
        if m.contains(.pdfInput)    { badges.append("pdf") }
        if m.contains(.imageOutput) { badges.append("img-out") }
        if m.contains(.audioOutput) { badges.append("audio-out") }
        if m.contains(.videoOutput) { badges.append("video-out") }
        return badges
    }

    /// [T-combo-restore-single] 多选开关的两个方向都要落到「当前模型」上：
    /// - 打开：把当前模型带进来，列表不会以「一个都没勾」开场（最少勾一个）
    /// - 关闭：勾选回到打开多选前的那个模型，而不是清空成什么都没有
    private func applyMultiToggle(_ on: Bool) {
        // [T-picker-multi-memory] 记下来：下次打开面板时按它恢复。
        multiSelectEnabled = on
        // 当前模型可能已经不在 store 里（供应商被删、模型被移除）——
        // 那就退回列表第一个可用模型，别让勾选落空。
        let current: String? = {
            let bound = config.currentEntryId?()
            if let bound, store.entry(for: bound) != nil { return bound }
            return firstAvailableEntryId
        }()
        if on {
            guard selectedEntryIds.isEmpty, let current else { return }
            selectedEntryIds = [current]
            selectionOrder = [current]
        } else {
            pickedThisVisit.removeAll()
            selectedEntryIds = current.map { Set([$0]) } ?? []
            selectionOrder = current.map { [$0] } ?? []
            selectedComboId = nil
        }
    }

    /// 列表里第一个可用模型，用于「当前模型已不存在」时兜底。
    private var firstAvailableEntryId: String? {
        (sections ?? []).lazy.compactMap { $0.entries.first?.id }.first
    }

    private func toggleSelection(_ entryId: String) {
        if selectedEntryIds.contains(entryId) {
            // [T-combo-min-one] 最少留一个：取消最后一个会被拒绝。勾 0 个
            // 退出等于没选，界面上也没法表达「用哪几个」，所以直接挡住。
            guard selectedEntryIds.count > 1 else { return }
            selectedEntryIds.remove(entryId)
            selectionOrder.removeAll { $0 == entryId }
        } else {
            selectedEntryIds.insert(entryId)
            selectionOrder.append(entryId)
            if config.checksProviders { pickedThisVisit.insert(entryId) }
            // [T-multi-picks-model-clears-group] 多选里勾具体模型 = 以模型为准，
            // 「模型分组」里已勾的分组全部取消（不关闭面板，可再手动勾回）。
            if isMulti, config.currentGroupId?() != nil {
                config.onClearGroup?()
            }
        }
        // [T-combo-untick-on-edit] 用户手动增删任何一项，就说明这条组合已经
        // 不是他刚选的那条了 —— 直接取消组合的勾，不去猜「现在像不像另一条
        // 组合」。猜出来的高亮会让人以为自己还在用原来那条。
        selectedComboId = nil
    }

    // MARK: - Cache-first loading [T-picker-cache-first]

    /// Serve the cache synchronously (so the sheet's FIRST frame already has
    /// rows), then recompute off the main actor and publish only if the result
    /// actually differs. With no cache, `sections` stays nil and the list shows
    /// its loading row until the first compute lands.
    /// Value snapshots only; no SwiftUI, credentials, preferences or live store on the worker.
    nonisolated private static func sessionSections(_ entries: [ModelEntry],
                                                      instances: [ProviderInstance],
                                                      recent: [String: String]) -> [InstanceSection] {
        let enabled = instances.filter(\.isEnabled)
        let ids = Set(enabled.map(\.id))
        var groups: [String: [ModelEntry]] = [:]
        for entry in entries where !entry.isHidden && ids.contains(entry.providerInstanceId) {
            if Task.isCancelled { return [] }
            groups[entry.providerInstanceId, default: []].append(entry)
        }
        var result: [InstanceSection] = []
        for type in ProviderType.allCases {
            for instance in enabled where instance.providerType == type {
                if Task.isCancelled { return [] }
                guard let group = groups.removeValue(forKey: instance.id) else { continue }
                var ordered = ProviderConfigStore.sortedByReleaseRank(group)
                if let id = recent[instance.id], let i = ordered.firstIndex(where: { $0.id == id }), i > 0 {
                    let last = ordered.remove(at: i)
                    ordered.insert(last, at: 0)
                }
                result.append((instance, ordered))
            }
        }
        return result
    }

    private func loadSections() {
        let revision = store.configRevision
        if !config.checksProviders || openingRevision == nil {
            recentIDs = UserDefaults.standard.dictionary(forKey: ProviderModelRecency.key) as? [String: String] ?? [:]
            if config.checksProviders {
                openingRevision = ProviderModelRecency.revision
                var ranks: [String: Int] = [:]
                for (index, id) in ProviderModelRecency.providerOrder.enumerated() { ranks[id] = index }
                openingRanks = ranks
            }
        }
        let key = cacheKey

        // Warm path — no spinner, no work on the presentation frame.
        if let cached = SectionCache.read(key: key, revision: revision) {
            if sectionsRevision != revision || sections == nil { sections = cached; sectionsRevision = revision; seedCollapse() }
        }
        // Already current for this revision: nothing to recompute.
        if sectionsRevision == revision, sections != nil { return }

        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            // Yield first so the sheet's presentation animation gets its frames
            // before the rebuild runs. This is what keeps "open" feeling instant
            // even on the cold path.
            await Task.yield()
            guard !Task.isCancelled else { return }
            let rebuilt: [InstanceSection]
            if config.checksProviders {
                let rows = store.config.modelEntries
                let providers = store.instances
                let recents = recentIDs
                let job = Task.detached(priority: .userInitiated) {
                    Self.sessionSections(rows, instances: providers, recent: recents)
                }
                rebuilt = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            } else {
                rebuilt = buildSections()
            }
            guard !Task.isCancelled, revision == store.configRevision, key == cacheKey else { return }
            SectionCache.write(key: key, revision: revision, value: rebuilt)
            // Skip a no-op publish so a refresh that changes nothing does not
            // re-render the list under the user.
            if sectionsRevision != revision || !sameSections(sections, rebuilt) {
                sections = rebuilt
                sectionsRevision = revision
                seedCollapse()
            }
        }
    }

    private func sameSections(_ a: [InstanceSection]?, _ b: [InstanceSection]) -> Bool {
        guard let a, a.count == b.count else { return false }
        for (x, y) in zip(a, b) {
            if x.instance.id != y.instance.id { return false }
            if x.entries.count != y.entries.count { return false }
            if !zip(x.entries, y.entries).allSatisfy({ $0.id == $1.id }) { return false }
        }
        return true
    }

    private func seedCollapse() {
        // [T-picker-cache-first] Nothing to seed from until rows exist; on the
        // cold path this is re-run once the first build publishes.
        guard !collapseSeeded, sections != nil else { return }
        collapseSeeded = true
        // Voice pickers (Voice Input / Output group binding, or an explicit audio
        // modality preference) exist specifically to browse and add TTS/ASR voices.
        // Dedicated voice providers carry many rows (Azure TTS ~39 voices, Doubao
        // 8, MiMo 9), so the default ">1 model → collapse to one row + Show N"
        // behavior hid every voice but the first behind a disclosure — users
        // reported the voices as "missing" from the Add Models list. In a voice
        // scenario, keep all sections expanded so every voice is immediately
        // visible. Non-voice pickers are unaffected.
        let prefs = config.effectivePreferModality
        let isVoiceScenario = prefs?.contains { $0 == .audioInput || $0 == .audioOutput } == true
        guard !isVoiceScenario else {
            collapsedInstanceIds = []
            return
        }
        var ids = Set<String>()
        // System is now an ordinary entry in the section list (its synthetic
        // instance), so this single loop collapses it too when it has >1 model
        // (the ~60 voice roster shouldn't fill the list).
        // [T-picker-cache-first] Seeds from whatever is loaded now; re-seeded
        // when the first async build lands (see `.onChange(of: sections)`).
        for item in (sections ?? []) where item.entries.count > 1 {
            ids.insert(item.instance.id)
        }
        collapsedInstanceIds = ids
    }
}


// MARK: - Explicit, read-only provider checks

@MainActor private final class PickerChecks: ObservableObject {
    enum Status: String {
        case listed = "已列出"
        case missing = "供应商未列出"
        case denied = "不可用"
        case unknown = "未核实"
    }
    struct Report {
        let instance: ProviderInstance
        var rows: [String: Status] = [:]
        var note: String
    }
    static let shared = PickerChecks()
    private init() {}
    @Published private(set) var reports: [String: Report] = [:]
    @Published private(set) var progress: (id: String, text: String)?
    private var task: Task<Void, Never>?

    // A token renewal anywhere bumps the global authRevision. It is not a
    // directory refresh. Ignore cosmetic changes and image endpoint probes,
    // but never reuse a result for another provider or a retargeted endpoint.
    private func matches(_ source: ProviderInstance, in store: ProviderConfigStore) -> Bool {
        guard let current = store.instance(for: source.id) else { return false }
        return current.id == source.id && current.providerType == source.providerType
            && current.credentialType == source.credentialType
            && current.effectiveCustomBaseURL == source.effectiveCustomBaseURL
            && current.appendV1Suffix == source.appendV1Suffix && current.azureMode == source.azureMode
            && current.effectiveCustomUserAgent == source.effectiveCustomUserAgent
    }

    func prune(_ store: ProviderConfigStore) {
        let kept = reports.filter { matches($0.value.instance, in: store) }
        if kept.count != reports.count { reports = kept }
    }

    func start(_ sections: [UnifiedModelPicker.InstanceSection]) {
        guard task == nil, !sections.isEmpty else { return }
        // One finite queue shared by both entry points, never a refresh on appear.
        task = Task { @MainActor in
            defer { progress = nil; task = nil }
            let store = ProviderConfigStore.shared
            let quota = QuotaStore.shared
            var refreshed = Set<QuotaSubjectID>()
            for (i, section) in sections.enumerated() {
                guard !Task.isCancelled else { return }
                let instance = section.instance
                let id = instance.id
                guard instance.isEnabled, matches(instance, in: store),
                      store.instance(for: id)?.isEnabled == true else { continue }
                progress = (id, "正在刷新 \(i + 1)/\(sections.count) · \(instance.label)")
                var report = await check(instance, entries: section.entries)
                guard !Task.isCancelled else { return }
                guard matches(instance, in: store) else { continue }
                // Commit this provider independently, before the balance request.
                // An inconclusive directory response is not a new row snapshot.
                if report.rows.isEmpty, let prior = reports[id], matches(prior.instance, in: store), !prior.rows.isEmpty {
                    report.rows = prior.rows
                    report.note += " · 保留上次核验状态"
                }
                reports[id] = report
                // Only requery an actual displayed prepaid balance. A limit or
                // a percentage isn't a balance, and aliases share one account.
                if let subject = quota.subjectId(for: id), quota.visibleBalance(id) != nil,
                   let head = quota.headline(instanceId: id), head.pool.kind == .prepaidBalance,
                   QuotaPickerHintRules.headerText(pool: head.pool, status: head.status) != nil,
                   refreshed.insert(subject).inserted {
                    let outcome = await quota.refresh(instanceId: id, forced: true, reason: "pickerBalanceTap")
                    switch outcome {
                    case .refreshed: break
                    case .blocked: report.note += " · 余额刷新受限"
                    case .failed: report.note += " · 余额刷新失败"
                    default: break
                    }
                    if !Task.isCancelled, matches(instance, in: store),
                       let current = reports[id], current.note != report.note {
                        reports[id] = report
                    }
                }
                await Task.yield()
            }
        }
    }

    private func check(_ instance: ProviderInstance, entries: [ModelEntry]) async -> Report {
        let unknown = Report(instance: instance, note: "未能核实模型目录，请稍后重试")
        if instance.azureMode { return Report(instance: instance, note: "此端点不支持在线目录核验") }
        switch (instance.providerType, instance.credentialType) {
        case (.antigravity, .apiKey), (.openAIResponses, .oauth), (.unsupported, _):
            return Report(instance: instance, note: "不支持在线目录核验")
        default: break
        }
        do {
            let directory = LiveModelDirectory()
            try await LiveModelDirectory.$current.withValue(directory) {
                _ = try await ProviderConfigStore.fetchModelsForInstance(instance, forceRefresh: true)
            }
            let snapshot = await directory.result
            guard !Task.isCancelled, !snapshot.listed.isEmpty || !snapshot.denied.isEmpty else { return unknown }
            var report = Report(instance: instance, note: "")
            var listed = 0, missing = 0, denied = 0, unsure = 0
            for (index, entry) in entries.enumerated() {
                if index.isMultiple(of: 128) {
                    await Task.yield()
                    if Task.isCancelled { return unknown }
                }
                let id = entry.baseModel.id
                if snapshot.denied.contains(id) {
                    report.rows[entry.id] = .denied
                    denied += 1
                } else if snapshot.listed.contains(id) {
                    report.rows[entry.id] = .listed
                    listed += 1
                } else if snapshot.complete {
                    report.rows[entry.id] = .missing
                    missing += 1
                } else {
                    report.rows[entry.id] = .unknown
                    unsure += 1
                }
            }
            report.note = "已列出 \(listed)"
            if missing > 0 { report.note += " · 供应商未列出 \(missing)" }
            if denied > 0 { report.note += " · 不可用 \(denied)" }
            if unsure > 0 { report.note += " · 未核实 \(unsure)" }
            return report
        } catch {
            switch error {
            case LiveModelDirectory.Failure.unsupported:
                return Report(instance: instance, note: "不支持在线目录核验")
            case LiveModelDirectory.Failure.access, LLMError.invalidAPIKey:
                return Report(instance: instance, note: "目录访问被拒绝，模型状态未核实")
            case ModelRefreshError.noCredential:
                return Report(instance: instance, note: "缺少凭据，模型状态未核实")
            default: return unknown
            }
        }
    }
}

@MainActor private struct PickerCheckButton: View {
    @ObservedObject var checks: PickerChecks
    let id: String?
    let start: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: start) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                    Text(verbatim: id == nil ? "一键刷新服务商模型可用状态与可用余额" : "单独刷新可用状态与余额")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(id == nil ? .subheadline.weight(.medium) : .caption)
                .foregroundStyle(.tint)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(checks.progress != nil)
            if let current = checks.progress, id == nil || id == current.id {
                Text(verbatim: current.text).font(.caption2).foregroundStyle(.secondary)
            } else if let id, let report = checks.reports[id] {
                Text(verbatim: report.note).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .textCase(nil)
    }
}

@MainActor private struct PickerModelStatus: View {
    @ObservedObject var checks: PickerChecks
    let entry: ModelEntry
    var body: some View {
        let result = checks.reports[entry.providerInstanceId]?.rows[entry.id]
        if let status = result ?? (entry.isUnavailableFromProvider ? .missing : nil) {
            Text(verbatim: status.rawValue)
                .font(.caption2.weight(.medium))
                .foregroundColor(status == .listed ? .green : status == .denied ? .red : .orange)
        }
    }
}
