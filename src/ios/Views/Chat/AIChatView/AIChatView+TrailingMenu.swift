//
//  AIChatView+TrailingMenu.swift
//  Minis - chat page (AIChatView)
//
//  AIChatView, the navigation bar's "..." menu: builds ChatTrailingMenu with
//  this page's actions, opens the share picker, starts a New Chat (confirming
//  first while a task runs) and runs Force Sync / Force Pull.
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
    // MARK: - Toolbar Trailing Menu

    @ViewBuilder
    var trailingMenu: some View {
        trailingMenuButton
    }

    /// [T-ios-navbar-menu-baritem] The menu with this page's actions; shown
    /// either inside the SwiftUI toolbar (`trailingMenu`) or as a real bar
    /// button by ChatNavMenuBarItemInstaller (`navBarMenuInstaller`).
    var trailingMenuButton: ChatTrailingMenuButton {
        // [T-ios-navbar-uikit-menu] FINAL: UIKit-owned button+menu. The
        // SwiftUI route is exhausted — with .equatable() the toolbar host
        // provably stopped ALL ToolbarContent rebuilds (device log
        // 2026-07-18 01:33: toolbarHostEval=1 across an entire session)
        // and the open menu STILL refreshed on tool-render/streaming
        // passes: SwiftUI's toolbar bridge re-pushes bar items on host
        // updates unconditionally, independent of content diffing. Only a
        // persistent UIKit anchor (the UIButton instance survives SwiftUI
        // updates; the presented UIMenu hangs off it) is immune — user-
        // verified to stop the refresh on 2026-07-17. sizeThatFits reports
        // the intrinsic icon size so the system wraps it in the same round
        // glass as a plain toolbar icon (fixes the earlier capsule).
        return ChatTrailingMenuButton(
            messagesEmpty: vm.messages.isEmpty,
            hasSession: vm.sessionId != nil,
            isForcePulling: isForcePulling,
            iCloudSyncEnabled: iCloudSyncEnabled,
            memoryEnabled: vm.memoryEnabled,
            speakEnabled: cached.vm.speakEnabled,
            showEnhancedCacheToggle: cached.vm.showEnhancedCacheToggle,
            enhancedCacheEnabled: cached.vm.enhancedCacheEnabled,
            showFastModeToggle: activeModelSupportsFastMode,
            speedTier: displayedSpeedTier,
            showUltrafast: activeModelSupportsUltrafast,
            keepAwakeEnabled: keepAwakeThisChat,
            screenSaverNowEnabled: screenSaverNowThisChat,
            onNewChat: { requestNewChatFromMenu() },
            // [T-chat-menu-compact-entry] Same effect as the /compact slash
            // command (AIChatViewModel+SlashCommands case "compact").
            onCompact: { vm.compactAll() },
            onClearChat: { showClearChatConfirm = true },
            onForceSync: { runForceSync() },
            onForcePull: { showForcePullConfirm = true },
            onOpenTerminal: { showTerminal = true },
            onOpenBrowser: { showBrowserSheet = true },
            onBrowseFiles: { showFileBrowser = true },
            onSkills: { showSessionSkills = true },
            onMCPs: { showSessionMCPs = true },
            onMemories: { showSessionMemory = true },
            setSpeakEnabled: { enabled in
                cached.vm.speakEnabled = enabled
                // Keep the persisted "Read replies" preference in lockstep.
                VoiceOutputPreferences.isEnabled = enabled
                if enabled {
                    // Explicit enable from the "…" menu → open expanded.
                    cached.vm.speechPlayerExpanded = true
                } else {
                    cached.vm.stopSpeech()
                }
            },
            setEnhancedCache: { newValue in
                if newValue && !UserDefaults.standard.bool(forKey: "enhancedCacheConfirmed") {
                    showEnhancedCacheAlert = true
                } else {
                    cached.vm.enhancedCacheEnabled = newValue
                }
            },
            // [T-codex-fast-mode] Persisted in UserDefaults; the providers read
            // it at request-build time, so a change applies to the very next
            // request. [T-codex-speed-tier] Tier + legacy Bool together.
            setSpeedTier: { tier in SpeedTierSettings.setTier(tier) },
            // [T-always-on] This chat only, in memory; cleared when the user
            // leaves the chat (ContentView).
            setKeepAwake: { on in
                if let key = vm.sessionId ?? vm.draftId {
                    AlwaysOnController.shared.setSessionOverride(on, for: key)
                }
            },
            // [T-always-on-now] This chat, any time ([T-keepawake-submenu]):
            // lasts until unchecked or the user leaves the chat.
            setScreenSaverNow: { on in
                if let key = vm.sessionId ?? vm.draftId {
                    AlwaysOnController.shared.setScreenSaverNow(on, for: key)
                }
            },
            onTokenUsage: { showTokenUsage = true },
            // LastAPIRequestBody + copySessionDataToClipboard are DEBUG-only (the
            // menu buttons that invoke these closures are #if DEBUG too); guard the
            // bodies so Release/archive builds — where those symbols are compiled
            // out — still link. Release keeps the closures as no-ops.
            onCopyRequests: {
                #if DEBUG
                let requests = LastAPIRequestBody.shared.getAll()
                if requests.isEmpty {
                    UIPasteboard.general.string = "(no requests captured)"
                } else {
                    let all = requests.enumerated().map { idx, req in
                        req.formatted(index: idx + 1)
                    }.joined(separator: "\n\n")
                    UIPasteboard.general.string = all
                }
                #endif
            },
            onCopySessionData: {
                #if DEBUG
                copySessionDataToClipboard()
                #endif
            },
            onShare: { openSharePicker(selecting: nil) },
            // [T-in-chat-search]
            onSearchInChat: { vm.chatSearch.activate(prefill: nil) },
            onDevelopmentAction: { route in
                if route == "spend" { showSpendSummary = true; return }
                if route == "instructions" { showInstructions = true; return }
                NotificationCenter.default.post(name: .developmentChatAction, object: nil,
                    userInfo: ["sessionID": vm.sessionId ?? vm.draftId ?? "", "route": route])
            }
        )
    }

    /// [T-ios-navbar-menu-baritem] Zero-size view that keeps the "..." on the
    /// navigation item as a UIBarButtonItem (see ChatNavMenuBarItemInstaller).
    @ViewBuilder
    var navBarMenuInstaller: some View {
        if ChatNavMenuBarItem.isEnabled {
            ChatNavMenuBarItemInstaller(menu: trailingMenuButton)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
    }

    /// [T-multi-select-share] Opens the share picker over this chat's messages as they
    /// are now, with the question or reply containing `messageId` selected (its text,
    /// not its tool calls or thinking; nil: nothing selected).
    func openSharePicker(selecting messageId: UUID?) {
        let messages = vm.messages
        let cells = ChatExportContent.cells(for: messages)
        guard !cells.isEmpty else { return }
        // [T-share-fold-tools] The same rows with tool runs folded the way the
        // chat folds them (and only as far, for a reply still being written).
        let folded = ChatExportContent.cells(for: messages, foldTools: true,
                                             runningMessageId: vm.toolFoldRunningMessageId,
                                             separators: vm.toolFoldSeparators)
        let startsFolded = ToolFoldPlanner.isEnabled
        let units = ChatShareUnits.group(messages.map(ChatShareUnitSource.init(message:)))
        let unit = messageId.flatMap { ChatShareUnits.unit(containing: $0, in: units)?.id }
        let title = titlePillSession?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        shareRequest = ChatShareRequest(
            cells: cells, foldedCells: folded, startsFolded: startsFolded, messages: messages,
            initialSelection: ChatShareCells.roundSelection(unit: unit, in: startsFolded ? folded : cells),
            title: (title?.isEmpty == false ? title : nil) ?? AppLocalized("New Chat"),
            vm: vm)
    }

    // MARK: - New Chat (menu entry)

    /// [T-new-chat-menu-entry] "New Chat" from the "…" menu. Streaming sessions
    /// get a confirm first (stopping the task is destructive); idle sessions go
    /// straight to the shared `.newChatRequested` path, which replaces the
    /// current chat with a fresh draft. Drafts aren't persisted until the first
    /// message, so leaving an empty/draft session this way leaves no residue,
    /// and a double-tap just re-mints the draft instead of creating two rows.
    private func requestNewChatFromMenu() {
        if vm.isProcessing {
            showNewChatStopConfirm = true
        } else {
            NotificationCenter.default.post(name: .newChatRequested, object: nil)
        }
    }

    // MARK: - Force Sync / Pull

    private func runForceSync() {
        guard let sid = vm.sessionId, !isForcePulling else { return }
        isForcePulling = true
        forcePullToast = AppLocalized("Marking for upload…")
        Task {
            let n = await ChatStore.shared.forceSyncSession(sid)
            if #available(iOS 17.0, *) {
                await MainActor.run { SyncCore.shared.scheduleSend(delay: 0.5) }
            }
            await MainActor.run {
                isForcePulling = false
                forcePullToast = AppLocalized("Marked \(n) records for sync. iCloud is uploading now.")
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    forcePullToast = nil
                }
            }
        }
    }

    func runForcePull() {
        guard let sid = vm.sessionId, !isForcePulling else { return }
        isForcePulling = true
        forcePullToast = AppLocalized("Pulling from iCloud…")
        Task {
            let outcome = await ChatStore.shared.forcePullSession(sessionId: sid)
            // Inbound hydration runs asynchronously after applyPortables
            // hands batches off to MainActor.processInbound, so wait a
            // beat before reloading. Two reloads cover the case where
            // the first one lands mid-batch.
            try? await Task.sleep(nanoseconds: 800_000_000)
            await vm.reloadMessagesFromDB(reason: "forcePull-tick1")
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await vm.reloadMessagesFromDB(reason: "forcePull-tick2")
            await MainActor.run {
                isForcePulling = false
                switch outcome {
                case .applied(let pulled, let deleted):
                    forcePullToast = AppLocalized("Pulled \(pulled) records · removed \(deleted) local")
                case .cloudEmpty:
                    forcePullToast = AppLocalized("iCloud has no records for this chat — local messages preserved")
                case .failed(let msg):
                    forcePullToast = AppLocalized("Force Pull failed: \(msg) — local messages preserved")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    forcePullToast = nil
                }
            }
        }
    }
}

import Foundation
import SwiftUI
import UIKit

enum InstructionJournal {
    struct Entry: Codable, Identifiable {
        let id: UUID
        let date: Date
        var text: String
        var pinned = false
    }
    struct Book: Codable {
        var enabled = false
        var rows: [Entry] = []
    }
    private static let lock = NSLock()
    private static func key(_ id: String) -> String { "minis.local.instructions.1." + id }
    static func read(_ id: String) -> Book {
        lock.lock(); defer { lock.unlock() }
        return load(id)
    }
    private static func load(_ id: String) -> Book {
        guard let data = UserDefaults.standard.data(forKey: key(id)),
              let book = try? JSONDecoder().decode(Book.self, from: data) else { return Book() }
        return book
    }
    static func erase(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: key(id))
    }
    static func mutate(_ id: String, _ change: (inout Book) -> Void) -> Book {
        lock.lock(); defer { lock.unlock() }
        var book = load(id)
        change(&book)
        if let data = try? JSONEncoder().encode(book) { UserDefaults.standard.set(data, forKey: key(id)) }
        return book
    }
    static func record(_ text: String, id: String?, draft: String? = nil, date: Date = Date()) {
        guard let id, !id.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var book = load(id)
        if let draft, draft != id, UserDefaults.standard.data(forKey: key(draft)) != nil {
            let previous = load(draft)
            book.enabled = previous.enabled
            book.rows.append(contentsOf: previous.rows)
            UserDefaults.standard.removeObject(forKey: key(draft))
        } else if !book.enabled { return }
        if book.enabled && !text.isEmpty { book.rows.insert(Entry(id: UUID(), date: date, text: text), at: 0) }
        if let data = try? JSONEncoder().encode(book) { UserDefaults.standard.set(data, forKey: key(id)) }
    }
}

struct InstructionSummary: View {
    let sid: String
    @Environment(\.dismiss) private var dismiss
    @State private var book = InstructionJournal.Book()
    @State private var page = 0
    @State private var editing: InstructionJournal.Entry?
    @State private var draft = ""
    @State private var removing: Set<UUID> = []
    @State private var confirm = false
    @State private var copied: UUID?
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy年M月d日EEEEHH:mm:ss"
        return f
    }()
    private var pages: Int { max(1, (book.rows.count + 49) / 50) }
    private var shown: [InstructionJournal.Entry] {
        let sorted = book.rows.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            return a.date > b.date
        }
        return Array(sorted.dropFirst(page * 50).prefix(50))
    }
    private func update(_ work: (inout InstructionJournal.Book) -> Void) {
        let next = InstructionJournal.mutate(sid, work)
        book = next
        page = min(page, max(0, (next.rows.count - 1) / 50))
    }
    private func remove(_ rows: [InstructionJournal.Entry]) {
        removing = Set(rows.map(\.id)); confirm = true
    }
    var body: some View {
        NavigationView {
            VStack(spacing: 8) {
                Toggle("记录本会话发送的指令", isOn: Binding(get: { book.enabled }, set: { value in update { $0.enabled = value } }))
                    .padding(.horizontal)
                Text(book.enabled ? "仅记录开启后发送的文字，保存在本机。" : "记录已关闭，不补录旧消息。")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Button("上一页") { page -= 1 }.disabled(page == 0)
                    Spacer()
                    Text("第 \(page + 1)/\(pages) 页 · 共 \(book.rows.count) 条").font(.subheadline)
                    Spacer()
                    Button("下一页") { page += 1 }.disabled(page + 1 >= pages)
                }.padding(.horizontal)
                List {
                    if book.rows.isEmpty { Text("暂无记录").foregroundColor(.secondary) }
                    ForEach(shown) { row in card(row) }
                }.listStyle(.plain).id(page)
                HStack {
                    Button("删除本页", role: .destructive) { remove(shown) }
                    Spacer()
                    Button("全部清空", role: .destructive) { remove(book.rows) }
                }.disabled(book.rows.isEmpty).padding()
            }
            .navigationTitle("用户发送指令汇总").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .alert("删除选定的 \(removing.count) 条记录？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { update { $0.rows.removeAll { removing.contains($0.id) } } }
            } message: { Text("不会修改原会话，删除后无法恢复。") }
            .sheet(item: $editing) { row in editor(row) }
        }.navigationViewStyle(.stack)
        .onAppear { book = InstructionJournal.read(sid) }
    }
    private func card(_ row: InstructionJournal.Entry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if row.pinned { Label("已置顶", systemImage: "pin.fill").font(.caption).foregroundColor(.orange) }
            Text(verbatim: row.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text(verbatim: Self.clock.string(from: row.date)).font(.caption.monospacedDigit()).foregroundColor(.secondary)
            HStack(spacing: 12) {
                Button(copied == row.id ? "已复制" : "复制") { UIPasteboard.general.string = row.text; copied = row.id }
                Button("编辑") { draft = row.text; editing = row }
                Button(row.pinned ? "取消置顶" : "置顶") {
                    update { current in
                        if let i = current.rows.firstIndex(where: { $0.id == row.id }) { current.rows[i].pinned.toggle() }
                    }
                    if !row.pinned { page = 0 }
                }
                Spacer(minLength: 0)
                Button("删除", role: .destructive) { remove([row]) }
            }.font(.subheadline).buttonStyle(.borderless)
        }.padding(.vertical, 8)
    }
    private func editor(_ row: InstructionJournal.Entry) -> some View {
        NavigationView {
            TextEditor(text: $draft).padding().navigationTitle("编辑记录").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            update { current in
                                if let i = current.rows.firstIndex(where: { $0.id == row.id }) { current.rows[i].text = draft }
                            }
                            copied = nil; editing = nil
                        }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }.navigationViewStyle(.stack)
    }
}
