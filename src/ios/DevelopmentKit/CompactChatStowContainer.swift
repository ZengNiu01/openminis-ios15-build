// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// One instance per ContentView/window. Only this container observes drag ticks;
/// ContentView keeps the reference in @State, not a process-wide singleton.
// Not @MainActor: this is created in a View's stored-property initializer,
// which is not a MainActor context. All mutation arrives from SwiftUI body /
// gesture callbacks on the main thread anyway, and the model is plain values.
final class ChatStowState: ObservableObject {
    @Published private(set) var motion = ChatStowMotion()

    func activate(_ route: String?) { update { $0.activate(route) } }

    /// Leave the docked mode regardless of the machine's current route — see
    /// `ChatStowMotion.resetToFullScreen`.
    func resetToFullScreen() { update { $0.resetToFullScreen() } }
    func showChat(for route: String) { update { $0.showChat(for: route) } }
    func toggle(for route: String) { update { $0.toggle(for: route) } }
    func changeDrag(for route: String, x: Double, y: Double, width: Double) {
        update { $0.changeDrag(for: route, x: x, y: y, width: width) }
    }
    func endDrag(for route: String, x: Double, y: Double,
                 predictedX: Double, width: Double) -> ChatStowMotion.Effect {
        var next = motion
        let effect = next.endDrag(for: route, x: x, y: y, predictedX: predictedX, width: width)
        if next != motion { motion = next }
        return effect
    }
    func cancelDrag(for route: String, token: UInt64? = nil) {
        update { $0.cancelDrag(for: route, token: token) }
    }

    /// Docked channel change: swap the chat in the strip, keep the mode.
    func activateKeepingPosition(_ route: String?) {
        update { $0.activateKeepingPosition(route) }
    }

    // MARK: - Docked swap handshake
    //
    // A navigationPath write normally means "open this chat", which resets the
    // container to full screen. Tapping a row while DOCKED means the opposite:
    // keep the mode, replace the strip's content. The caller therefore declares
    // the swap first; the container consumes the expectation when the route it
    // expected actually arrives. Expiry keeps a deferred background write from
    // poisoning an unrelated later navigation.
    private var pendingSwapRoute: String?
    private var pendingSwapAt = Date.distantPast

    func expectDockedSwap(to route: String) {
        pendingSwapRoute = route
        pendingSwapAt = Date()
    }

    /// One-shot. Returns true only for the route that was announced within the
    /// last 3 seconds.
    func consumeDockedSwapExpectation(for route: String?) -> Bool {
        guard let route, let expected = pendingSwapRoute,
              expected == route,
              Date().timeIntervalSince(pendingSwapAt) < 3 else {
            if pendingSwapRoute != nil, Date().timeIntervalSince(pendingSwapAt) >= 3 {
                pendingSwapRoute = nil
            }
            return false
        }
        pendingSwapRoute = nil
        return true
    }
    private func update(_ body: (inout ChatStowMotion) -> Void) {
        var next = motion
        body(&next)
        if next != motion { motion = next }
    }
}

/// The two WHOLE navigation hosts are siblings. The chat's navigation bar and
/// opaque UIKit backing therefore move with the chat, never over the list.
/// The list's host is genuinely sized to 84%, so its title, toolbar, search,
/// rows and bottom controls all use the same available width.
struct CompactChatStowContainer<ListContent: View, ChatContent: View>: View {
    let routeID: String?
    @ObservedObject var state: ChatStowState
    let onReturnToList: (String) -> Void
    let listContent: ListContent
    /// The chat page receives the container's state reference plus its route
    /// key instead of a closure, so nothing has to be @escaping here.
    let chat: (String, Bool) -> ChatContent
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var dragSpace
    @GestureState private var gestureActive = false
    @State private var suppressCurrentDrag = false

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width)
            let height = max(0, geometry.size.height)
            let reveal = state.motion.reveal(for: routeID)
            // Same reason as reveal(for:): the mode, not the route identity,
            // decides whether the strip is docked. Otherwise the frame between
            // the path write and the machine's catch-up sizes the list to full
            // width and lets touches through to the covered chat.
            let docked = routeID != nil && state.motion.isDocked
            // While entering/exiting, keep the list's target layout stable;
            // the moving chat reveals it progressively rather than reflowing it
            // at every pixel. The outer host, not a list row, owns this width.
            let listWidth = routeID != nil && (docked || reveal > 0)
                ? width * CGFloat(ChatStowMotion.dockFraction) : width
            ZStack(alignment: .leading) {
                listContent
                    .frame(width: listWidth, height: height, alignment: .leading)
                    .allowsHitTesting(routeID == nil || docked)
                    .accessibilityHidden(routeID != nil && !docked)
                if let route = routeID {
                    chatSurface(route: route, docked: docked, width: width, height: height)
                        .offset(x: width * CGFloat(reveal))
                        .transition(.move(edge: .trailing))
                        .zIndex(1)
                }
            }
            .frame(width: width, height: height, alignment: .leading)
            .coordinateSpace(name: dragSpace)
            .background(Color(UIColor.systemBackground).ignoresSafeArea())
            .onChange(of: geometry.size) { _ in
                // No cached pixel offsets survive rotation/window resizing.
                // Cancel an in-flight drag, retaining the last settled mode.
                suppressCurrentDrag = gestureActive
                if let route = routeID { state.cancelDrag(for: route) }
            }
        }
        .onAppear { state.activate(routeID) }
        .onChange(of: routeID) { route in
            suppressCurrentDrag = false
            if state.consumeDockedSwapExpectation(for: route) {
                // Docked "channel change": same mode, different chat in the strip.
                withAnimation(.easeInOut(duration: 0.22)) {
                    state.activateKeepingPosition(route)
                }
            } else {
                state.activate(route)
            }
        }
        .onChange(of: scenePhase) { phase in
            guard phase != .active else { return }
            suppressCurrentDrag = gestureActive
            if let route = routeID { state.cancelDrag(for: route) }
        }
        .onChange(of: gestureActive) { active in
            guard !active else { return }
            suppressCurrentDrag = false
            guard let route = routeID, let token = state.motion.drag?.token else { return }
            // SwiftUI resets GestureState for BOTH completion and cancellation.
            // Defer just one main turn: normal onEnded already consumed its
            // token; cancellation restores the settled point. A later gesture
            // or route cannot be cancelled by this old token.
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.2)) {
                    state.cancelDrag(for: route, token: token)
                }
            }
        }
    }

    private func chatSurface(route: String, docked: Bool, width: CGFloat, height: CGFloat) -> some View {
        // The closure passes only the settled flag and a route-checked action
        // into AIChatView; message rendering does not observe each drag tick.
        chat(route, docked)
        .frame(width: width, height: height)
        .allowsHitTesting(!docked)
        .accessibilityHidden(docked)
        .overlay {
            if docked {
                // A genuine button consumes touches: the narrow strip must
                // expand, never edit/send/tap a link in the covered chat UI.
                Button {
                    withAnimation(.easeInOut(duration: 0.28)) { state.showChat(for: route) }
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("展开会话")
            }
        }
        // One recognizer, one origin snapshot; none of this is attached to the
        // iPad detail column. Children keep their normal vertical scrolling.
        .simultaneousGesture(dragGesture(route: route, width: width))
    }

    private func dragGesture(route: String, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named(dragSpace))
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard !suppressCurrentDrag else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    state.changeDrag(for: route, x: Double(value.translation.width),
                                     y: Double(value.translation.height), width: Double(width))
                }
            }
            .onEnded { value in
                if suppressCurrentDrag {
                    suppressCurrentDrag = false
                    state.cancelDrag(for: route)
                    return
                }
                var effect = ChatStowMotion.Effect.none
                withAnimation(.easeInOut(duration: 0.28)) {
                    effect = state.endDrag(for: route, x: Double(value.translation.width),
                                           y: Double(value.translation.height),
                                           predictedX: Double(value.predictedEndTranslation.width),
                                           width: Double(width))
                }
                if state.motion.isDocked {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                      to: nil, from: nil, for: nil)
                }
                if effect == .returnToList {
                    // Path-driven removal + .transition; no delayed dismiss()
                    // which could pop a different session 180ms later.
                    onReturnToList(route)
                }
            }
    }
}
