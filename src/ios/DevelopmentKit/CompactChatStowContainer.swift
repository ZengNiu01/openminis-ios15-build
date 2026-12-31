// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

extension Animation {
    /// [T-stow-spring] 停靠位移统一使用的阻尼弹簧。
    ///
    /// 停靠/展开/换台后自动展开/拖动松手吸附，全部走这一条曲线：
    /// 起步缓（用户能感知内容已换）、中段快（不让用户等）、收尾干脆且不过冲。
    /// 用 easeInOut 时起止是匀速的，看起来会"顿一下再冲出去"；弹簧自带阻尼，
    /// 视觉上更自然，同一动作的总时长也比"0.24 秒停顿 + 0.30 秒动画"短得多。
    static let stowDamped = Animation.spring(response: 0.34, dampingFraction: 0.86)
}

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

    func beginExit(_ ticket: ChatStowMotion.Exit) {
        update { $0.beginExit(ticket) }
    }
    func finishExit(_ ticket: ChatStowMotion.Exit) {
        update { $0.finishExit(ticket) }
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

    /// [T-stow-exit-arrow] 返回箭头和右滑必须走同一条出口。
    ///
    /// 箭头原来直接调 `returnFromCompactChat`，在按钮事务里同步清
    /// `navigationPath` —— 整棵 `NavigationStack` 同帧消失，撞 SwiftUI 的
    /// MovableLock（SIGILL）。右滑在 1.15.67 已经改成走容器的
    /// `exitToFullList`（先滑出、0.22s 后再清路由），箭头却漏了。
    ///
    /// 箭头只调这里登记"请求退出"，容器在 `onChange(of: exitRequestRoute)`
    /// 里走同一条 `exitToFullList`。一次性，按路由核对，过期作废。
    private var pendingExitRoute: String?
    private var pendingExitAt = Date.distantPast
    /// [T-stow-exit-arrow] `pendingExitRoute` 是私有普通属性，@Published 的
    /// `motion` 不会因为登记而变（route 没变），容器观察不到。所以再发一个单调
    /// 递增的计数器，让 SwiftUI 的 onChange 能听到这一下，却又不关心它的值。
    @Published private(set) var exitRequestTick = 0

    // Selection wins even if the new route equals the outgoing one. The
    // epoch invalidates a consumed request waiting for the next main turn.
    private(set) var exitEpoch: UInt64 = 0

    func cancelExitForNavigation() {
        pendingExitRoute = nil
        exitEpoch &+= 1
        update { $0.cancelExitForNavigation() }
    }

    func requestExitToFullList(for route: String) {
        pendingExitRoute = route
        pendingExitAt = Date()
        exitRequestTick &+= 1
    }

    /// 一次性消费：只对刚登记的同一个路由返回 true。
    func consumeExitRequest(for route: String?) -> Bool {
        guard let route, let expected = pendingExitRoute,
              expected == route,
              Date().timeIntervalSince(pendingExitAt) < 3 else {
            if pendingExitRoute != nil, Date().timeIntervalSince(pendingExitAt) >= 3 {
                pendingExitRoute = nil
            }
            return false
        }
        pendingExitRoute = nil
        return true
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
    // Read the live parent route, not the copy captured when a gesture began.
    let currentRoute: () -> String?
    let onExitBegan: (String) -> Void
    let onReturnToList: (String) -> Void
    let listContent: ListContent
    /// The chat page receives the container's state reference plus its route
    /// key instead of a closure, so nothing has to be @escaping here.
    let chat: (String, Bool) -> ChatContent
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var dragSpace
    @GestureState private var gestureActive = false
    @State private var suppressCurrentDrag = false
    /// [T-stow-dock-toggle] 外观设置里的开关。关掉时容器只做"整页会话 + 列表"
    /// 的承载，不再有窄条、不再有拖动手势。
    @AppStorage(StowPreferences.enabledKey) private var dockEnabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width)
            let height = max(0, geometry.size.height)
            let motion = state.motion
            let reveal = motion.reveal(for: routeID)
            let docked = dockEnabled && routeID != nil && motion.isDocked
            let exiting = motion.exit != nil && motion.exit?.route == routeID
            // Drag and exit change only the offset. Layout follows the settled
            // mode, never the animated fraction (which also hits 1 on exit).
            let collapsed = docked
            let listWidth = collapsed ? width * CGFloat(ChatStowMotion.dockFraction) : width
            ZStack(alignment: .leading) {
                listContent
                    .frame(width: listWidth, height: height, alignment: .leading)
                    .animation(nil, value: collapsed)
                    .allowsHitTesting(!exiting && (routeID == nil || docked))
                    .accessibilityHidden(routeID != nil && !docked)
                if let route = routeID {
                    // Changing docked also re-arms composer geometry. Never
                    // send a synthetic mode change just to swallow taps.
                    StowChatLayer(
                        route: route,
                        docked: docked,
                        dockEnabled: dockEnabled,
                        width: width,
                        height: height
                    ) {
                        chatSurface(route: route, docked: docked, width: width, height: height)
                    }
                    .equatable()
                    .allowsHitTesting(!exiting)
                    .accessibilityHidden(exiting)
                    .offset(x: width * CGFloat(reveal))
                    .transition(.identity)
                    .zIndex(1)
                }
            }
            .frame(width: width, height: height, alignment: .leading)
            .coordinateSpace(name: dragSpace)
            .background {
                // Animate a separate scalar, not a modifier enclosing either
                // navigation tree. Only the terminal sample posts to the queue.
                if #unavailable(iOS 17.0) {
                    StowExitMarker(animatableData: exiting ? 1 : 0,
                                   ticket: motion.exit, finish: finishExit)
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background(Color(UIColor.systemBackground).ignoresSafeArea())
            .onChange(of: geometry.size) { _ in
                // No cached pixel offsets survive rotation/window resizing.
                // Cancel an in-flight drag, retaining the last settled mode.
                suppressCurrentDrag = gestureActive
                if let route = routeID { state.cancelDrag(for: route) }
            }
        }
        .onAppear {
            state.activate(routeID)
            // 开关本来就是关的话，motion 里可能还留着别的窗口/上次会话的停靠态。
            if !dockEnabled { state.resetToFullScreen() }
        }
        .onChange(of: routeID) { route in
            suppressCurrentDrag = false
            // [T-stow-no-reentry] onChange 发生在视图更新期间，直接改 @Published
            // 的 motion 会重入 SwiftUI 的布局锁（SIGILL）。推迟一个 runloop 再写。
            let isSwap = state.consumeDockedSwapExpectation(for: route)
            DispatchQueue.main.async {
                guard currentRoute() == route else { return }
                if isSwap {
                    // Docked "channel change": same mode, different chat in the strip.
                    withAnimation(.stowDamped) {
                        state.activateKeepingPosition(route)
                    }
                } else {
                    state.activate(route)
                }
            }
        }
        .onChange(of: state.exitRequestTick) { _ in
            // [T-stow-exit-arrow] 左上角返回箭头登记了退出请求：走和右滑完全
            // 相同的出口（先滑出屏幕，动画结束后才清路由）。箭头本身只写了
            // 这个计数器，没在按钮事务里碰 navigationPath。
            guard let route = routeID,
                  state.consumeExitRequest(for: route) else { return }
            exitToFullList(route: route)
        }
        .onChange(of: dockEnabled) { on in
            // [T-stow-dock-toggle] 关掉开关时如果正停着，立刻收回整页；
            // motion 里残留的 0.84 位移不清会留在屏幕上。重新打开时要把
            // 路由接回 motion，否则拖动会因为 routeID 不匹配而失效。
            suppressCurrentDrag = false
            if on {
                state.activate(routeID)
            } else {
                state.resetToFullScreen()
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
                withAnimation(.spring(response: 0.30, dampingFraction: 0.90)) {
                    state.cancelDrag(for: route, token: token)
                }
            }
        }
    }

    @ViewBuilder
    private func chatSurface(route: String, docked: Bool, width: CGFloat, height: CGFloat) -> some View {
        // The closure passes only the settled flag and a route-checked action
        // into AIChatView; message rendering does not observe each drag tick.
        let surface = chat(route, docked)
        .frame(width: width, height: height)
        .allowsHitTesting(!docked)
        .accessibilityHidden(docked)
        .overlay {
            if docked {
                // A genuine button consumes touches: the narrow strip must
                // expand, never edit/send/tap a link in the covered chat UI.
                Button {
                    withAnimation(.stowDamped) { state.showChat(for: route) }
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("展开会话")
            }
        }
        // One recognizer, one origin snapshot; none of this is attached to the
        // iPad detail column. Children keep their normal vertical scrolling.
        // [T-stow-dock-toggle] 关闭停靠时不挂这个手势：它既要让位给系统的
        // 右滑返回，也不该把会话推进一个用不到的窄条状态。
        if dockEnabled {
            surface.simultaneousGesture(dragGesture(route: route, width: width))
        } else {
            // [T-stow-dock-toggle] 停靠关掉也要保留"右滑回会话列表"：只认向右的
            // 明显横划，斜着滑/纵向滚动不拦。手势只做退出，不再把会话推进窄条。
            surface.simultaneousGesture(backToListGesture(route: route))
        }
    }

    /// 停靠关闭时的右滑返回：一次性的退出判定，没有中途位移。
    ///
    /// [T-stow-dock-toggle] 改路径必须推迟一个 runloop：手势回调发生在 SwiftUI 的
    /// 布局/事务里，同步写 navigationPath 会触发 MovableLock 重入，SIGILL 闪退
    /// （2026-12-24 的 ZengniuMinis crash 报告就是这条栈）。
    private func backToListGesture(route: String) -> some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .named(dragSpace))
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard dx > 90, abs(dy) < abs(dx) * 0.75 else { return }
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                to: nil, from: nil, for: nil)
                // 与停靠开启时同一条退出路径：先推离屏幕，等动画走完再清路由。
                exitToFullList(route: route)
            }
    }

    private func dragGesture(route: String, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named(dragSpace))
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard dockEnabled else { return }
                guard !suppressCurrentDrag else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    state.changeDrag(for: route, x: Double(value.translation.width),
                                     y: Double(value.translation.height), width: Double(width))
                }
            }
            .onEnded { value in
                guard dockEnabled else {
                    state.cancelDrag(for: route)
                    return
                }
                if suppressCurrentDrag {
                    suppressCurrentDrag = false
                    state.cancelDrag(for: route)
                    return
                }
                var effect = ChatStowMotion.Effect.none
                withAnimation(.stowDamped) {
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
                    // [T-stow-exit-gap] 先把会话整块推出屏幕再移除路由；直接清
                    // path 会让停靠位残留的 16% 窄条凭空消失。
                    exitToFullList(route: route)
                }
            }
    }

    // Both the arrow and a committed swipe get here. Keep @Published and
    // navigation writes outside SwiftUI's gesture / layout transaction.
    private func exitToFullList(route: String) {
        let epoch = state.exitEpoch
        DispatchQueue.main.async {
            guard state.exitEpoch == epoch else { return }
            guard currentRoute() == route, state.motion.exit == nil else { return }
            let ticket = ChatStowMotion.Exit(route: route)
            if reduceMotion {
                state.beginExit(ticket)
            } else if #available(iOS 17.0, *) {
                withAnimation(.easeOut(duration: 0.22), completionCriteria: .removed) {
                    state.beginExit(ticket)
                } completion: {
                    DispatchQueue.main.async { finishExit(ticket) }
                }
            } else {
                withAnimation(.easeOut(duration: 0.22)) { state.beginExit(ticket) }
            }
            guard state.motion.exit == ticket else { return }
            onExitBegan(route)
            if reduceMotion {
                DispatchQueue.main.async { finishExit(ticket) }
                return
            }
            // Interrupted/removed animations may not deliver a final sample.
            // Never use this watchdog to time the normal route removal.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { finishExit(ticket) }
        }
    }

    private func finishExit(_ ticket: ChatStowMotion.Exit) {
        guard state.motion.exit == ticket else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            state.finishExit(ticket)
            if currentRoute() == ticket.route { onReturnToList(ticket.route) }
        }
    }
}

/// iOS 15 also needs completion, not a timer racing the render loop. The
/// marker interpolates alongside offset, without invalidating the parent.
private struct StowExitMarker: View, Animatable {
    var animatableData: CGFloat {
        didSet {
            guard animatableData == 1, let ticket else { return }
            let complete = finish
            DispatchQueue.main.async { complete(ticket) }
        }
    }
    let ticket: ChatStowMotion.Exit?
    let finish: (ChatStowMotion.Exit) -> Void
    var body: some View { Color.clear }
}

/// [T-stow-drag-jank] Only re-evaluate the chat content when something that
/// actually changes it changes. The drag offset lives outside this view, so a
/// 60fps flick never rebuilds the navigation host or the message list.
///
/// `build` is a closure on purpose: taking the content as a parameter meant the
/// container's per-frame body re-evaluation still *constructed* it — a new
/// MinisNavigationStack plus two lifecycle closure objects allocated every
/// frame. With a builder, those allocations only happen when `==` says the
/// content really changed.
private struct StowChatLayer<Content: View>: View, Equatable {
    let route: String
    let docked: Bool
    let dockEnabled: Bool
    let width: CGFloat
    let height: CGFloat
    let build: () -> Content

    static func == (lhs: StowChatLayer<Content>, rhs: StowChatLayer<Content>) -> Bool {
        lhs.route == rhs.route && lhs.docked == rhs.docked
            && lhs.dockEnabled == rhs.dockEnabled
            && lhs.width == rhs.width && lhs.height == rhs.height
    }

    var body: some View { build() }
}
