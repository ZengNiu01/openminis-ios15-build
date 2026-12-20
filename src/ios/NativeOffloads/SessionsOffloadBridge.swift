//
//  SessionsOffloadBridge.swift
//  MinisApp
//
//  Swift bridge for minis-sessions-cli offload.
//  Provides synchronous @objc entry points that query ChatStore.
//

import Foundation

private let logger = AppLogger(category: "SessionsOffload")

/// The one scheme the OS registers for this app (`zengniu-minis`). A
/// `minis://sessions/<id>` link is accepted by the in-app router but is not what
/// an external tap or a Markdown link can resolve, so every session link the CLI
/// prints has to use this prefix.
private let sessionLinkPrefix = "zengniu-minis://sessions/"

@objc public class SessionsOffloadBridge: NSObject {

    // MARK: - List / Search Sessions

    /// Query sessions with optional filters. Returns NSDictionary with "sessions" array.
    /// Thread-safe: uses Task.detached to call ChatStore actor, blocks caller until done.
    /// Call from any thread EXCEPT main (semaphore would deadlock main).
    @objc public static func querySessions(
        sessionIds: [String]?,
        keywords: [String]?,
        startDate: Date?,
        endDate: Date?,
        limit: Int
    ) -> NSDictionary {
        // ChatStore is an actor — bridge into async via semaphore + Task.detached.
        // Called from the iSH guest thread (never main), so blocking is safe.
        let sem = DispatchSemaphore(value: 0)
        var result: [[String: Any]] = []

        Task.detached {
            let metas = await ChatStore.shared.querySessionsMeta(
                sessionIds: sessionIds,
                keywords: keywords,
                limit: limit,
                startDate: startDate,
                endDate: endDate
            )

            let dateFmt = DateFormatter()
            dateFmt.dateFormat = "yyyy-MM-dd HH:mm"

            let projects = await MainActor.run {
                for meta in metas { DevelopmentSessionLinks.register(meta.id) }
                return DevelopmentWorkspaceStore.shared.sessionProjects
            }
            result = metas.map { m in
                var dict: [String: Any] = [
                    "session_id": m.id,
                    "started_at": dateFmt.string(from: m.startedAt),
                    "last_active": dateFmt.string(from: m.lastActive),
                    "message_count": m.messageCount,
                ]
                if let project = projects[m.id] { dict["project_id"] = project }
                dict["session_url"] = sessionLinkPrefix + m.id
                if let t = m.title { dict["title"] = t }
                if let p = m.preview { dict["preview"] = p }
                if let s = m.source { dict["source"] = s }
                return dict
            }
            sem.signal()
        }
        sem.wait()

        return [
            "count": result.count,
            "sessions": result,
        ] as NSDictionary
    }

    // MARK: - Search Messages

    /// Search messages across sessions by keywords. Returns NSDictionary with "messages" array.
    @objc public static func searchMessages(
        sessionIds: [String]?,
        keywords: [String],
        startDate: Date?,
        endDate: Date?,
        limit: Int
    ) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var result: [[String: Any]] = []

        Task.detached {
            let matches = await ChatStore.shared.searchMessages(
                sessionIds: sessionIds,
                keywords: keywords,
                limit: limit,
                startDate: startDate,
                endDate: endDate
            )

            let dateFmt = DateFormatter()
            dateFmt.dateFormat = "yyyy-MM-dd HH:mm"

            result = matches.map { m in
                // [T-search-cli-title] session_title mirrors SessionList row's
                // `session.title ?? "Untitled"` fallback so CLI users can
                // identify a hit's conversation by name instead of having to
                // cross-reference the raw UUID against `list`.
                [
                    "session_id": m.sessionId,
                    "session_title": m.sessionTitle ?? "Untitled",
                    "message_id": m.messageId,
                    "role": m.role,
                    "created_at": dateFmt.string(from: m.createdAt),
                    "snippet": m.snippet,
                ] as [String: Any]
            }
            sem.signal()
        }
        sem.wait()

        return [
            "count": result.count,
            "messages": result,
        ] as NSDictionary
    }

    // MARK: - Load Messages by Session ID

    /// Load a page of messages for a specific session. Returns NSDictionary with "messages" array and pagination info.
    /// `full` switches the per-message text cap from 1000 to 50000 chars; messages whose
    /// stored text exceeds the cap are still truncated and marked with "truncated": true.
    /// [T-sessions-cli-messages-date-filter] (GH#200) `startDate`/`endDate`
    /// forward the CLI's `--start`/`--end` down to ChatStore. They were absent
    /// from this signature entirely, which is why the ObjC layer had nothing to
    /// pass and the flags were silently dropped.
    ///
    /// [T-sessions-cli-tool-calls] `tools` adds `tool_calls` / `tool_results`
    /// arrays to each message: the exact tool name, the full input JSON (as a
    /// string, e.g. the real shell command) and the full output, each capped at
    /// the same per-field `max_chars` as `text`. Purely additive: with
    /// `tools == false` the output has exactly the previous keys and values
    /// (the envelope's `tools` key is only added when it is true), and with it
    /// on every pre-existing field keeps its name, type and meaning.
    @objc public static func loadMessages(
        sessionId: String,
        offset: Int,
        limit: Int,
        full: Bool,
        tools: Bool,
        startDate: Date?,
        endDate: Date?
    ) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var result: [[String: Any]] = []
        var totalCount = 0
        let maxChars = full ? 50_000 : 1_000

        Task.detached {
            let messages = await ChatStore.shared.loadMessagePage(
                sessionId: sessionId,
                offset: offset,
                limit: limit,
                maxChars: maxChars,
                startDate: startDate,
                endDate: endDate,
                includeTools: tools
            )
            // Counted over the SAME range so `total` describes the filtered set
            // the caller is paging through, not the whole session.
            totalCount = await ChatStore.shared.messageCount(sessionId: sessionId,
                                                             startDate: startDate,
                                                             endDate: endDate)

            let dateFmt = DateFormatter()
            dateFmt.dateFormat = "yyyy-MM-dd HH:mm"

            result = messages.map { m in
                var dict: [String: Any] = [
                    "message_id": m.messageId,
                    "role": m.role,
                    "created_at": dateFmt.string(from: m.createdAt),
                    "text": m.text,
                ]
                if m.truncated { dict["truncated"] = true }
                if tools {
                    dict["tool_calls"] = m.toolUses.map { tu -> [String: Any] in
                        var call: [String: Any] = [
                            "tool_use_id": tu.toolUseId,
                            "name": tu.name,
                            "input": String(tu.input.prefix(maxChars)),
                        ]
                        if tu.input.count > maxChars { call["input_truncated"] = true }
                        return call
                    }
                    dict["tool_results"] = m.toolResults.map { tr -> [String: Any] in
                        var res: [String: Any] = [
                            "tool_use_id": tr.toolUseId,
                            "success": tr.success,
                            "output": String(tr.output.prefix(maxChars)),
                        ]
                        if let status = tr.status { res["status"] = status }
                        if tr.output.count > maxChars { res["output_truncated"] = true }
                        return res
                    }
                }
                return dict
            }
            sem.signal()
        }
        sem.wait()

        var envelope: [String: Any] = [
            "session_id": sessionId,
            "offset": offset,
            "limit": limit,
            "full": full,
            "max_chars": maxChars,
            "total": totalCount,
            "count": result.count,
            "messages": result,
        ]
        // Only present when asked for, so the default output keeps exactly
        // its previous key set.
        if tools { envelope["tools"] = true }
        return envelope as NSDictionary
    }

    // MARK: - Shared helpers

    /// Every project `--project` would accept, for the model to pick from
    /// before handing work to another one (`apelin_project_list`'s equivalent).
    @objc public static func listProjects() -> NSDictionary {
        // Every call comes from the iSH guest thread. Blocking the main thread
        // here would wait on the MainActor task below forever, so a call from
        // main is refused instead of deadlocking.
        guard !Thread.isMainThread else {
            return [
                "ok": false,
                "error": "main_thread_call",
                "hint": "listProjects must not be called on the main thread",
            ] as NSDictionary
        }
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]
        Task { @MainActor in
            let workspace = DevelopmentWorkspaceStore.shared
            // The list lives in memory and is only filled by the development
            // screen's own refresh. A CLI call early in a launch (or after the
            // host restarted) would otherwise answer `projects: []` and every
            // `--project` would look nonexistent. Ask the host once when it is
            // empty; a refresh failure is reported, not silently answered with
            // an empty list.
            if workspace.projects.isEmpty {
                await workspace.reload()
                if workspace.projects.isEmpty {
                    output = [
                        "ok": false,
                        "error": "project_list_unavailable",
                        "hint": workspace.error ?? "the development host returned no projects",
                    ]
                    sem.signal(); return
                }
            }
            let listed: [[String: Any]] = workspace.projects.map { project in
                [
                    "project_id": project.id,
                    "folder": project.name,
                    "display_name": project.title,
                    "category": project.category,
                    "is_current": project.id == workspace.selectedProjectID,
                ]
            }
            output = ["ok": true, "action": "projects", "count": listed.count, "projects": listed]
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }

    /// How `--project` resolved, including the case that used to be answered
    /// wrongly: two projects can share a display name, and picking the first
    /// one would hand the task to a project the caller did not mean.
    enum ProjectLookup {
        case found(DevelopmentProject)
        /// Two or more projects matched the reference equally well.
        case ambiguous([String])
        case notFound
    }

    /// A project by its projectID first, then by folder name, then by the name
    /// the sidebar shows — the same order `apelin_project_list` documents, so a
    /// reference that works in one place works in the other. Exact match only:
    /// a prefix match could hand the task to the wrong project. When several
    /// projects match at the same level the answer is ambiguous, never "the
    /// first one".
    @MainActor
    static func resolveProject(
        _ reference: String, in workspace: DevelopmentWorkspaceStore
    ) -> ProjectLookup {
        let wanted = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return .notFound }
        let all = workspace.projects
        if let byID = all.first(where: { $0.id == wanted }) { return .found(byID) }
        let byFolder = all.filter { $0.name == wanted }
        if byFolder.count == 1 { return .found(byFolder[0]) }
        if byFolder.count > 1 { return .ambiguous(byFolder.map(\.id)) }
        let byTitle = all.filter { $0.title == wanted }
        if byTitle.count == 1 { return .found(byTitle[0]) }
        if byTitle.count > 1 { return .ambiguous(byTitle.map(\.id)) }
        return .notFound
    }

    /// Resolve a binding source to a readable model display name.
    /// Returns nil when no matching entry is found.
    @MainActor
    private static func resolveBindingModelName(_ binding: SessionModelBinding) -> String? {
        let store = ProviderConfigStore.shared
        switch binding.primarySource {
        case .group(_, let resolvedEntryId):
            return store.entry(for: resolvedEntryId)?.model.displayName
        case .directEntry(let modelEntryId, _):
            return store.entry(for: modelEntryId)?.model.displayName
        }
    }

    /// Wait for `vm.isProcessing` to flip to false OR a timeout to elapse.
    /// Returns true if completed, false if timed out.
    @MainActor
    private static func waitForCompletion(vm: AIChatViewModel, timeoutSeconds: Int) async -> Bool {
        let effective = max(timeoutSeconds > 0 ? timeoutSeconds : 120, 1)
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { @MainActor in
                for await processing in vm.$isProcessing.values {
                    if !processing { return true }
                }
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(effective) * 1_000_000_000)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// Load attachment files from disk and stage them on the VM.
    /// Returns the number of attachments successfully added.
    /// Stages attachments onto the target vm. `dropped` names every path whose
    /// bytes could not be read, so the caller reports them instead of the
    /// prompt looking delivered while its files silently vanished. A path that
    /// only exists inside another chat's guest filesystem is exactly such a
    /// case: this reads host paths, and per-chat guest roots are not aliases of
    /// one another.
    @MainActor
    private static func stageAttachments(
        paths: [String], on vm: AIChatViewModel
    ) -> (added: Int, dropped: [String]) {
        var added = 0
        var dropped: [String] = []
        for path in paths {
            guard let data = FileManager.default.contents(atPath: path), !data.isEmpty else {
                logger.info("attachment file unreadable or empty: \(path)")
                dropped.append(path)
                continue
            }
            let name = (path as NSString).lastPathComponent
            vm.addDataAttachment(data: data, fileName: name)
            added += 1
        }
        return (added, dropped)
    }

    // MARK: - Send Prompt

    /// Send a prompt to a new or existing session.
    /// - Parameters:
    ///   - sessionId: nil → create a new session; non-nil → follow up an existing session.
    ///   - prompt: User message text.
    ///   - attachmentPaths: Absolute file paths to attach. Bridge reads bytes itself.
    ///   - modelEntryId: nil → leave the resolver alone (uses Agent Loop default).
    ///                   non-nil → install a session-level directEntry binding before send().
    ///   - source: Written to `vm.sessionSource` on new sessions (e.g. "cli").
    ///
    /// Returns immediately once the prompt has been dispatched. `status` is
    /// the truthful outcome of `submitProgrammaticPrompt`: "Running" (a new
    /// loop started), "Queued" (the session was busy — the prompt runs as a
    /// fresh turn when its loop ends), or ok:false with `error` when the vm
    /// declined it. The caller polls via `getSessionStatus` — the prior
    /// `--wait` / `--timeout` blocking mode was removed because the iSH
    /// shell is single-threaded and blocking it deadlocked agent loops that
    /// dispatched prompts then tried to do further work.
    ///
    /// [T-p0-programmatic-prompt] This used to do `vm.inputText = prompt;
    /// vm.send()` and answer `ok: true, status: Running` unconditionally.
    /// `send()` silently returns while `isProcessing` is true, so a send into
    /// a busy session — including an agent sending to ITSELF from a
    /// shell_execute — reported success and did nothing.
    @objc public static func sendPrompt(
        sessionId: String?,
        prompt: String,
        attachmentPaths: [String],
        sharedPaths: [String],
        modelEntryId: String?,
        source: String,
        projectReference: String?,
        title: String?,
        fsContext: UInt64
    ) -> NSDictionary {
        // Called from the iSH guest thread; blocking the main thread here would
        // wait on the MainActor task below forever.
        guard !Thread.isMainThread else {
            return [
                "ok": false,
                "error": "main_thread_call",
                "hint": "sendPrompt must not be called on the main thread",
            ] as NSDictionary
        }
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]

        let issuingSessionID = MinisFsRouter.shared.sid(for: fsContext)
        Task { @MainActor in
            let workspace = DevelopmentWorkspaceStore.shared
            if let target = sessionId, !target.isEmpty {
                guard await ChatStore.shared.getSession(target) != nil else {
                    output = ["ok": false, "error": "session_not_found", "session_id": target]
                    sem.signal(); return
                }
                // Sending a development task is not a phone-control operation.
                // The target above is resolved from real persisted session data.
            }
            // Resolve / create the VM.
            let vm: AIChatViewModel
            let isNew: Bool
            if let sid = sessionId, !sid.isEmpty {
                let (cached, fresh) = ViewModelCache.shared.getOrCreate(for: sid)
                vm = cached
                if fresh { await vm.loadSession() }
                isNew = false
            } else {
                // An explicit --project wins over inheriting the issuer's
                // project: that inheritance is the default, not the only rule.
                // Resolution happens before the session exists so a typo fails
                // fast instead of opening an unbound conversation.
                var targetProject: DevelopmentProject?
                if let projectReference, !projectReference.isEmpty {
                    // The project list is memory-only (filled by the
                    // development screen). Reading an empty cache as "no such
                    // project" was a false negative; ask the host first.
                    if workspace.projects.isEmpty { await workspace.reload() }
                    switch Self.resolveProject(projectReference, in: workspace) {
                    case .found(let resolved):
                        targetProject = resolved
                    case .ambiguous(let ids):
                        output = [
                            "ok": false,
                            "error": "project_ambiguous",
                            "project": projectReference,
                            "candidates": ids,
                            "hint": "the display name matches more than one project — pass the projectID from list --projects",
                        ]
                        sem.signal(); return
                    case .notFound:
                        output = [
                            "ok": false,
                            "error": workspace.projects.isEmpty ? "project_list_unavailable" : "project_not_found",
                            "project": projectReference,
                            "hint": "minis-sessions-cli list --projects, or name the project by its folder name or projectID",
                        ]
                        sem.signal(); return
                    }
                }
                vm = ViewModelCache.shared.createDraft()
                vm.sessionSource = source.isEmpty ? "cli" : source
                let inherited = issuingSessionID.flatMap { workspace.projectID(for: $0) }
                let bindTo = targetProject?.id ?? inherited
                let sid = await vm.ensureSessionReturningId()
                if let bindTo {
                    workspace.bind(sessionID: sid, projectID: bindTo)
                }
                // Same registration `list` does for every session it reports:
                // the Markdown renderer only turns a bare UUID into a link for
                // ids it knows, and session creation registers it on a later
                // main-actor hop that this reply must not depend on.
                DevelopmentSessionLinks.register(sid)
                if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await ChatStore.shared.updateSessionTitle(
                        sid, title: title.trimmingCharacters(in: .whitespacesAndNewlines), category: nil)
                }
                isNew = true
            }

            guard let sid = vm.sessionId else {
                output = [
                    "ok": false,
                    "error": "session_unavailable",
                ]
                sem.signal()
                return
            }

            // Apply model override if requested.
            if let entryId = modelEntryId, !entryId.isEmpty {
                let store = ProviderConfigStore.shared
                guard store.entry(for: entryId) != nil else {
                    output = [
                        "ok": false,
                        "error": "model_not_found",
                        "model_entry_id": entryId,
                    ]
                    sem.signal()
                    return
                }
                let binding = SessionModelBinding(
                    sessionId: sid,
                    primarySource: .directEntry(modelEntryId: entryId)
                )
                store.setBinding(binding, for: sid)
            }

            // Attachments. Reported, never assumed: a path this process
            // cannot read is listed as dropped in the reply.
            let staging = stageAttachments(paths: attachmentPaths, on: vm)

            // Files this chat publishes so the receiving chat can read them.
            // The published guest path travels in the prompt because that is
            // where the other chat's model looks for it. Nothing is copied: the
            // publish is a hard link, and the path keeps working after this
            // chat is deleted.
            var delivered = prompt
            var published: [String] = []
            if !sharedPaths.isEmpty {
                do {
                    let grants = try DevelopmentTransferStore.shared.publish(
                        guestPaths: sharedPaths, sourceSID: issuingSessionID ?? "")
                    published = grants.map(\.guestPath)
                    let listing = published.map { "- \($0)" }.joined(separator: "\n")
                    delivered += "\n\n[handoff] These files were published for this chat and can be read as-is:\n" + listing
                } catch {
                    output = [
                        "ok": false,
                        "error": "share_unavailable",
                        "detail": error.localizedDescription,
                    ]
                    sem.signal(); return
                }
            }

            // Send through the one programmatic channel.
            let outcome = vm.submitProgrammaticPrompt(delivered, origin: .cli, silent: true)

            // Resolve model name for the response.
            var modelName = vm.selectedModel.displayName
            if let binding = ProviderConfigStore.shared.binding(for: sid),
               let resolved = resolveBindingModelName(binding) {
                modelName = resolved
            }

            // A ready-made jump button for the reply. The reader sees a tappable
            // chip, not a URL (see MarkdownNSRenderer.isSessionJumpURL), so the
            // model only has to paste this field instead of assembling a link.
            let projectTitle = workspace.project(for: sid)?.title ?? ""
            // `??` takes an autoclosure, which cannot be async, so the lookup
            // is done first and folded in afterwards.
            var resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 }
            if resolvedTitle == nil {
                resolvedTitle = (await ChatStore.shared.getSession(sid))?.title
            }
            let sessionTitle = resolvedTitle ?? sid
            let buttonLabel = projectTitle.isEmpty ? sessionTitle : projectTitle + " / " + sessionTitle
            let buttonMarkdown = "[\u{2192} \u{8f6c}\u{5230}\u{300c}" + buttonLabel
                + "\u{300d}](" + sessionLinkPrefix + sid + ")"

            switch outcome {
            case .sent, .queued:
                output = [
                    "ok": true,
                    "action": "send",
                    "session_id": sid,
                    "is_new_session": isNew,
                    "model_name": modelName,
                    "status": outcome == .sent ? "Running" : "Queued",
                    "queued": outcome == .queued,
                    "queue_position": outcome == .queued ? vm.promptQueue.count : 0,
                    "prompt": delivered,
                    "response_text": "",
                    "attachments_staged": staging.added,
                    "attachments_dropped": staging.dropped,
                    "shared": published,
                    "project_id": workspace.projectID(for: sid) ?? "",
                    "project_name": workspace.project(for: sid)?.title ?? "",
                    // Same scheme `list` hands back in session_url, and the one
                    // the OS actually registers — a `minis://` link only works
                    // inside the app's own router, so a link the model passes to
                    // the user has to use this one.
                    "link": sessionLinkPrefix + sid,
                    "button_markdown": buttonMarkdown,
                ]
            case .rejected(let reason):
                output = [
                    "ok": false,
                    "action": "send",
                    "session_id": sid,
                    "is_new_session": isNew,
                    "model_name": modelName,
                    "error": "send_rejected",
                    "reason": reason,
                    "prompt": delivered,
                ]
            }
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }

    // MARK: - Retry Message

    /// Retry (re-run) from a specific user message in an existing session.
    /// - Parameters:
    ///   - sessionId: Session to operate on.
    ///   - messageId: nil → retry from last user message; non-nil → match by UUID string.
    ///   - attachmentPaths: Non-empty replaces original attachments; empty preserves them.
    ///
    /// Always returns immediately with status "Retrying" once the retry has
    /// been dispatched. The 30-second pre-dispatch wait on the existing
    /// `isProcessing` flag is preserved — that's a guard against racing an
    /// active stream, not a `--wait` blocking mode. The post-dispatch
    /// blocking behavior was removed for the same single-threaded-shell
    /// reason as `sendPrompt`.
    @objc public static func retryMessage(
        sessionId: String,
        messageId: String?,
        attachmentPaths: [String]
    ) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]

        Task { @MainActor in
            let (vm, fresh) = ViewModelCache.shared.getOrCreate(for: sessionId)
            if fresh { await vm.loadSession() }

            // If a prior run is still in flight, wait briefly (capped at 30s)
            // so retry doesn't race the active stream.
            if vm.isProcessing {
                _ = await waitForCompletion(vm: vm, timeoutSeconds: 30)
            }

            // Locate the target user message.
            let target: ChatMessage?
            if let mid = messageId, !mid.isEmpty {
                target = vm.messages.first { $0.role == .user && $0.id.uuidString == mid }
            } else {
                target = vm.messages.last { $0.role == .user }
            }
            guard let targetMessage = target else {
                output = [
                    "ok": false,
                    "error": "message_not_found",
                    "session_id": sessionId,
                ]
                sem.signal()
                return
            }

            // Build replacement attachments (mirror RetryRunIntent's stage-then-detach pattern).
            var replacementAttachments: [InputAttachment]? = nil
            if !attachmentPaths.isEmpty {
                let countBefore = vm.attachments.count
                _ = stageAttachments(paths: attachmentPaths, on: vm)
                if vm.attachments.count > countBefore {
                    replacementAttachments = Array(vm.attachments.dropFirst(countBefore))
                    vm.attachments.removeSubrange(countBefore...)
                }
            }

            vm.retryFromMessage(targetMessage.id, replacementAttachments: replacementAttachments)

            // Resolve model name.
            var modelName = vm.selectedModel.displayName
            if let binding = ProviderConfigStore.shared.binding(for: sessionId),
               let resolved = resolveBindingModelName(binding) {
                modelName = resolved
            }

            output = [
                "ok": true,
                "action": "retry",
                "session_id": sessionId,
                "message_id": targetMessage.id.uuidString,
                "model_name": modelName,
                "status": "Retrying",
                "prompt": String(targetMessage.content.prefix(100)),
                "response_text": "",
            ]
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }

    // MARK: - Open Session (navigate UI to a given session)

    /// Routes the app UI to the given session, mirroring what
    /// `minis://sessions/<id>` does. Validates that the session exists
    /// (via ChatStore) before posting the open-session notification so
    /// a typo from the CLI doesn't leave the user staring at a stale
    /// navigation. Returns immediately — UI navigation happens on the
    /// main actor on the next runloop.
    @objc public static func openSession(sessionId: String) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]

        Task.detached {
            let session = await ChatStore.shared.getSession(sessionId)
            guard let session else {
                output = [
                    "ok": false,
                    "action": "open",
                    "error": "session_not_found",
                    "session_id": sessionId,
                ]
                sem.signal()
                return
            }
            await MainActor.run {
                NotificationCenter.default.post(
                    name: .openSessionFromIntent,
                    object: nil,
                    userInfo: ["sessionId": session.id]
                )
            }
            output = [
                "ok": true,
                "action": "open",
                "session_id": session.id,
                "title": session.title ?? "",
            ]
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }

    // MARK: - Get Session Status

    /// [T-subagent-termination] Last assistant text and last tool call of a
    /// stored transcript. Tool results travel in user rows; the tool's name is
    /// on the assistant row that called it.
    static func lastActivity(in raws: [RawMessage]) -> (message: String, tool: (name: String, status: String, result: String)?) {
        var message = ""
        for raw in raws.reversed() where raw.role == .assistant && !raw.isInternalBridge {
            let text = raw.parts.compactMap { part -> String? in
                if case .text(let t) = part { return t }
                return nil
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { message = text; break }
        }
        var names: [String: String] = [:]
        for raw in raws where raw.role == .assistant {
            for part in raw.parts {
                if case .toolUse(let tu) = part { names[tu.toolUseId] = tu.name }
            }
        }
        for raw in raws.reversed() {
            guard let tr = raw.parts.reversed().compactMap({ part -> ToolResult? in
                if case .toolResult(let tr) = part { return tr }
                return nil
            }).first else { continue }
            let status = tr.status ?? (tr.success ? "success" : "failed")
            return (message, (names[tr.toolUseId] ?? "tool", status, SubAgentTerminationRules.summarize(tr.output)))
        }
        return (message, nil)
    }

    /// Query session status — works whether or not the VM is in cache.
    @objc public static func getSessionStatus(sessionId: String) -> NSDictionary {
        let sem = DispatchSemaphore(value: 0)
        var output: [String: Any] = [:]

        Task { @MainActor in
            // SessionActivityTracker is the authoritative is-running signal —
            // VM may have been evicted from cache but the tracker survives.
            let isRunning = SessionActivityTracker.shared.isActive(sessionId)

            // Pull canonical session metadata from the DB.
            let session = await ChatStore.shared.getSession(sessionId)
            guard let session else {
                output = [
                    "ok": false,
                    "error": "session_not_found",
                    "session_id": sessionId,
                ]
                sem.signal()
                return
            }

            // Resolve model display name via the session binding.
            var modelName = session.modelId
            if let binding = ProviderConfigStore.shared.binding(for: sessionId),
               let resolved = resolveBindingModelName(binding) {
                modelName = resolved
            }

            // lastMessage / lastTool: prefer live VM when cached, fall back to DB.
            var lastMessage = session.lastMessage ?? ""
            var lastTool = ""
            var lastToolStatus = ""
            var lastToolResult = ""
            if let vm = ViewModelCache.shared.get(for: sessionId) {
                if let lastAssistant = vm.messages.last(where: { $0.role == .assistant }) {
                    let textBlocks = lastAssistant.blocks
                        .filter { $0.kind == .text }
                        .map { $0.content }
                    let joined = textBlocks.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty { lastMessage = joined }
                    let toolBlock = lastAssistant.blocks.last { block in
                        switch block.kind {
                        case .text, .thinking, .info: return false
                        default: return true
                        }
                    }
                    if let toolBlock {
                        lastTool = toolBlock.toolSummary ?? toolBlock.toolDescription
                    }
                }
                if let snap = AIChatViewModel.lastToolSnapshot(of: vm) {
                    lastToolStatus = snap.status
                    lastToolResult = snap.summary
                }
            }
            // [T-subagent-termination] `getSession` does not select the last
            // message, so with the VM evicted (any session not opened since
            // launch) both fields used to come back "" - 68 of 72 sub agent
            // sessions in the 2026-10-04 field report, normal endings
            // included. Read them from the stored transcript instead.
            if lastMessage.isEmpty || lastTool.isEmpty {
                let fromDB = Self.lastActivity(in: await ChatStore.shared.loadMessages(sessionId: sessionId))
                if lastMessage.isEmpty { lastMessage = fromDB.message }
                if lastTool.isEmpty, let tool = fromDB.tool {
                    lastTool = tool.name
                    lastToolStatus = tool.status
                    lastToolResult = tool.result
                }
            }

            // [T-subagent-termination] How a sub agent run ended. A record still
            // `running` with nothing alive behind it is reported (and stored) as
            // `interrupted`.
            let jobAlive = AgentJobRegistry.shared.list().contains {
                $0.runSessionId == sessionId && ($0.state == .running || $0.state == .pending)
            }
            let vmBusy = ViewModelCache.shared.get(for: sessionId)?.isProcessing ?? false
            let termination = SubAgentTerminationStore.shared.resolved(
                sessionId: sessionId, isLive: isRunning || jobAlive || vmBusy)

            let dateFmt = DateFormatter()
            dateFmt.dateFormat = "yyyy-MM-dd HH:mm"

            var data: [String: Any] = [
                "session_id": session.id,
                "title": session.title ?? "",
                "model_name": modelName,
                "is_running": isRunning,
                "last_message": lastMessage,
                "last_tool": lastTool,
                "updated_at": dateFmt.string(from: session.updatedAt),
            ]
            if !lastToolStatus.isEmpty { data["last_tool_status"] = lastToolStatus }
            // The last tool's result, summarised - what to read when the run
            // ended without a final message.
            if !lastToolResult.isEmpty { data["last_tool_result"] = lastToolResult }
            if let parent = session.parentSessionId { data["parent_session_id"] = parent }
            if let termination {
                data.merge(termination.payload()) { _, new in new }
            }
            output = [
                "ok": true,
                "action": "status",
                "data": data,
            ]
            sem.signal()
        }
        sem.wait()
        return output as NSDictionary
    }
}
