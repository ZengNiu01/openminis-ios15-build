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

    var stackLayout: some View {
        CompactChatStowContainer(
            routeID: compactChatRouteID,
            state: stowState,
            onReturnToList: { route in returnFromCompactChat(expectedRoute: route) },
            listContent: MinisNavigationStack { sessionList(useNavigationLinks: true) },
            chat: { id, docked, toggle in
                MinisNavigationStack {
                    compactChatContent(id: id, docked: docked, onToggle: toggle)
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
    private func compactChatContent(id: String, docked: Bool,
                                    onToggle: @escaping () -> Void) -> some View {
        if id.hasPrefix("remote:") {
            let parts = id.split(separator: ":", maxSplits: 2)
            if parts.count == 3 {
                AIChatView(sessionId: String(parts[2]), remoteDeviceId: String(parts[1]),
                           supportsStow: true, stowDocked: docked, onToggleStow: onToggle)
                    .id(id)
            } else {
                Button("返回会话列表") { returnFromCompactChat(expectedRoute: id) }
            }
        } else {
            AIChatView(sessionId: Self.isNewSessionId(id) ? nil : id,
                       draftId: Self.isNewSessionId(id) ? id : nil,
                       initialGroupId: Self.extractGroupId(from: id),
                       supportsStow: true, stowDocked: docked, onToggleStow: onToggle)
                .id(id)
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
        withAnimation(.easeInOut(duration: 0.22)) {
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
                       // [T-stow-split-only] iPad 分栏：列表已在左列，
                       // 这一列不能再收缩成分屏，否则会话被挤成一条。
                       supportsStow: false)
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
