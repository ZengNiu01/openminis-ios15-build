//
//  ContentView+Layout.swift
//  Minis - home screen (session list, navigation, settings entry)
//
//  ContentView, layout: `splitLayout` (MinisNavigationSplitView for iPad / wide
//  windows), `stackLayout` (MinisNavigationStack for iPhone / narrow windows) and
//  the split view's `detailView`. `body` picks one by width.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI
import UIKit

private let shareLog = AppLogger(category: "Share")
private let draftLog = AppLogger(category: "DraftSession")

extension ContentView {
    // MARK: - Split Layout (iPad / wide window)

    var splitLayout: some View {
        // [T-ios-gh29-font-scale-split-column] App-base font scale for the iPad
        // split view. `appFontScale()` is environment-based (`.dynamicTypeSize`),
        // and SwiftUI environment does NOT bridge across MinisNavigationSplitView's
        // per-column UIHostingController boundaries — applying it on the
        // container (the previous GH#29 fix) left the column contents unscaled,
        // which is why the font slider still didn't take effect on iPad/Mac.
        // Apply it INSIDE each column instead so the modifier lands on the
        // hosting boundary's inner side and reaches the content. The earlier
        // session-switch / tap lag is a separate issue (ChatSession Array `==`
        // in SwiftUI's transaction flush; an A/B test confirmed the font
        // injection is not its cause), so per-column injection is safe here.
        MinisNavigationSplitView(columnVisibility: $columnVisibility) {
            sessionList(useNavigationLinks: false)
                .appFontScale()
        } detail: {
            detailView
                .appFontScale()
        }
    }

    // MARK: - Stack Layout (iPhone / narrow window)

    /// Navigation stays in navigationPath for share/quick-action/background
    /// routing. Rendering no longer pushes chat into the list's opaque host.
    var compactChatRouteID: String? { navigationPath.values.last?.base as? String }

    /// Leave the docked mode and land on the full-screen session list.
    ///
    /// This is the "there is no chat to dock" landing: the strip is a place for
    /// a chat, so with no chat left the place itself goes away. Clearing the
    /// path and settling the machine together keeps the routing and the visual
    /// state from disagreeing for a frame.
    func exitDockToFullList() {
        currentStackSessionId = nil
        selectedSessionId = nil
        navigationPath = MinisNavigationPath()
        stowState.resetToFullScreen()
    }

    /// After sessions were removed: if the compact route is one of them, both the
    /// docked strip and the pushed chat are pointing at a chat that no longer
    /// exists.
    ///
    /// A delete from the sidebar never touched `navigationPath` — only the
    /// selection — so deleting the chat that happened to be docked left the
    /// strip rendering a session id the list no longer had (the reported
    /// "残留已经删除的会话"). The same hole applied to the open full-screen
    /// chat, whose detail pane kept a dead route behind a cleared selection.
    ///
    /// While docked, prefer another session of the same project: the mode is a
    /// place and a deletion elsewhere should not evict the user from it. Only
    /// when the project has nothing left does the dock close and the full list
    /// come back.
    func pruneDeletedRoutes(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let route = compactChatRouteID ?? currentStackSessionId
        guard let route, ids.contains(route) else { return }
        if !isWideLayout, stowState.motion.isDocked {
            if let next = dockedChatForProject(developmentWorkspace.selectedProjectID) {
                stowState.expectDockedSwap(to: next)
                stowState.activateKeepingPosition(next)
                currentStackSessionId = next
                navigationPath = MinisNavigationPath([next])
                return
            }
            exitDockToFullList()
            return
        }
        currentStackSessionId = nil
        selectedSessionId = nil
        navigationPath = MinisNavigationPath()
        if stowState.motion.isDocked { stowState.activate(nil) }
    }

    var stackLayout: some View {
        CompactChatStowContainer(
            routeID: compactChatRouteID,
            state: stowState,
            currentRoute: { isWideLayout ? nil : compactChatRouteID },
            onExitBegan: { suspendCompactExitUI(for: $0) },
            onReturnToList: { route in returnFromCompactChat(expectedRoute: route) },
            listContent: MinisNavigationStack { sessionList(useNavigationLinks: true) },
            chat: { id, docked in
                MinisNavigationStack {
                    compactChatContent(id: id, docked: docked)
                }
                .id(id)
                .onAppear {
                    if currentStackSessionId != id {
                        currentStackSessionId = id
                        previousStackSessionId = id
                    }
                    SessionBadgeStore.shared.remove(.unread, for: id)
                    shareLog.info("🔄SESSION stackNav APPEAR id=\(id)")
                    HangDetector.mark("chat appear")
                }
                .onDisappear {
                    shareLog.info("🔄SESSION stackNav DISAPPEAR id=\(id)")
                    HangDetector.mark("chat disappear")
                }
            })
    }

    @ViewBuilder
    private func compactChatContent(id: String, docked: Bool) -> some View {
        if id.hasPrefix("remote:") {
            let parts = id.split(separator: ":", maxSplits: 2)
            if parts.count == 3 {
                AIChatView(sessionId: String(parts[2]), remoteDeviceId: String(parts[1]),
                           stowDocked: docked, stowState: stowState, stowRoute: id,
                           onReturnToChatList: { returnFromCompactChat(expectedRoute: id) })
                    .id(id)
            } else {
                Button("返回会话列表") { returnFromCompactChat(expectedRoute: id) }
            }
        } else {
            AIChatView(sessionId: Self.isNewSessionId(id) ? nil : id,
                       draftId: Self.isNewSessionId(id) ? id : nil,
                       initialGroupId: Self.extractGroupId(from: id),
                       stowDocked: docked, stowState: stowState, stowRoute: id,
                       // 停靠关闭时左上角箭头用它回列表（dismiss 对自定义 path 无效）。
                       onReturnToChatList: { returnFromCompactChat(expectedRoute: id) })
                .id(id)
        }
    }

    /// The navigationPath observer normally suspends streaming *after* the
    /// animation and resumes 0.4s later. Cover the slide itself too. An exit
    /// superseded without a path change must never leave the VM suspended.
    @MainActor
    private func suspendCompactExitUI(for route: String) {
        guard previousStackSessionId == route,
              let vm = ViewModelCache.shared.get(for: route),
              vm.isProcessing, !vm.isTransitionSuspended else { return }
        vm.setSuspendedForTransition(true)
        // Use the same bounded, weak resume as the path observer. Do not
        // depend on another navigation event: a swap or cache eviction can
        // bypass its lookup. setSuspendedForTransition is idempotent.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak vm] in
            vm?.setSuspendedForTransition(false)
        }
    }

    private func returnFromCompactChat(expectedRoute: String) {
        // An outgoing gesture must not close a new chat or a deferred target.
        guard compactChatRouteID == expectedRoute else { return }
        pendingBackgroundNavigation = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                          to: nil, from: nil, for: nil)
        // A deeper path (launch / share / notification appends) steps back one
        // level and shows the route underneath; only the top of a one-deep path
        // returns to the list. The tracker follows the route that stays on
        // screen, so the path observer's incoming/outgoing pair stays correct.
        let stepsBack = navigationPath.count > 1
        // Already off screen: don't transition both navigation hosts again.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if stepsBack {
                navigationPath.removeLast()
                currentStackSessionId = compactChatRouteID
            } else {
                currentStackSessionId = nil
                navigationPath = MinisNavigationPath()
            }
        }
    }

    // MARK: - Detail View

    @ViewBuilder
    private var detailView: some View {
        if let id = selectedSessionId {
            // Draft sessions always pass nil — the VM creates a real session internally
            // on first send. The .id() ensures each draft gets its own View lifecycle.
            let isDraft = Self.isNewSessionId(id)
            let effectiveId: String? = isDraft ? nil : id
            AIChatView(sessionId: effectiveId, draftId: isDraft ? id : nil,
                       initialGroupId: Self.extractGroupId(from: id),
                       // iPad 分栏：列表已在左列，这一列不参与停靠，
                       // 所以不传 stowState/stowRoute（canStow 为 false）。
                       stowDocked: false)
                .id(id)
                .onAppear {
                    draftLog.info("🔑DRAFT detailView APPEAR id=\(id) effectiveId=\(effectiveId ?? "nil") isDraft=\(isDraft)")
                }
                .onDisappear {
                    draftLog.info("🔑DRAFT detailView DISAPPEAR id=\(id)")
                }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text("No Conversation Selected")
                    .font(.title3.bold())
                Text("Select a conversation or start a new one")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
