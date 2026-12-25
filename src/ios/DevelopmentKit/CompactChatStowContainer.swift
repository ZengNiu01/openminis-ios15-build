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

    /// 退出到列表前的最后一格位移（整块出屏），见 `ChatStowMotion.pushFullyOffscreen`.
    func pushFullyOffscreen(for route: String) {
        update { $0.pushFullyOffscreen(for: route) }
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
    /// [T-stow-exit-gap] 退出过渡：路由已（或即将）清空，但会话还要先整块滑出屏幕。
    /// 此状态存在期间，列表宽度与位移都按停靠位维持，避免同帧跳变。
    @State private var exitingRoute: String?
    private let exitDuration: Double = 0.18

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width)
            let height = max(0, geometry.size.height)
            let effectiveRoute = routeID ?? exitingRoute
            // 位移不再按开关一刀切 0：关闭停靠时的退出要先把会话推出屏幕再删路由，
            // 否则整棵 NavigationStack 在渲染中消失，会撞 SwiftUI 的 MovableLock。
            // 停靠态本身仍由下面的 docked 门控，关掉开关不会停在窄条。
            let reveal = state.motion.reveal(for: routeID ?? exitingRoute)
            // Same reason as reveal(for:): the mode, not the route identity,
            // decides whether the strip is docked. Otherwise the frame between
            // the path write and the machine's catch-up sizes the list to full
            // width and lets touches through to the covered chat.
            let docked = dockEnabled && effectiveRoute != nil && state.motion.isDocked
            let exiting = exitingRoute != nil
            // While entering/exiting, keep the list's target layout stable;
            // the moving chat reveals it progressively rather than reflowing it
            // at every pixel. The outer host, not a list row, owns this width.
            // [T-stow-drag-jank] While a finger is down the width must not change
            // at all — a single flip reflows the whole list, and on a left-pull
            // (0.84 → 0) the old `reveal > 0.35` test fired exactly mid-gesture,
            // when 35% of the list was still visible. Freeze it to the drag's own
            // origin (it started docked or it did not) so neither direction
            // reflows while dragging; the one width change then happens after
            // release, when the chat covers the list.
            let collapsed: Bool = {
                guard dockEnabled, effectiveRoute != nil else { return false }
                if let drag = state.motion.drag {
                    return docked || drag.startedDocked
                }
                return docked || reveal > 0.35
            }()
            let listWidth = collapsed ? width * CGFloat(ChatStowMotion.dockFraction) : width
            ZStack(alignment: .leading) {
                listContent
                    .frame(width: listWidth, height: height, alignment: .leading)
                    .allowsHitTesting(routeID == nil || docked)
                    .accessibilityHidden(routeID != nil && !docked)
                if let route = effectiveRoute {
                    // [T-stow-drag-jank] 拖动每帧都会改 revealFraction，容器 body 因此
                    // 每帧重算。这里的 content 是 MinisNavigationStack{AIChatView} ——
                    // 整棵代表 UIKit 的树。每帧重新构造并 diff 它，60fps 必然掉帧。
                    // StowChatLayer 的 Equatable 只比较真正影响内容的 route/docked/尺寸，
                    // 位移交给外层 offset，所以拖动期间 content 完全不求值。
                    // [T-stow-drag-jank] Drag ticks must not reflow the list. Collapse it only once
                    // the chat has already covered most of the screen; before that the
                    // list keeps its full width, so a right-swipe never triggers a
                    // whole-list relayout on its first frame (that was a visible hitch).
                    // Expanding back goes through the same threshold while the list is
                    // still covered, so the restore is invisible.
                    StowChatLayer(
                        route: route,
                        docked: docked || exiting,
                        width: width,
                        height: height
                    ) {
                        chatSurface(route: route,
                                    docked: docked || exiting,
                                    width: width,
                                    height: height)
                    }
                    .equatable()
                    .offset(x: width * CGFloat(reveal))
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
        .onAppear {
            state.activate(routeID)
            // 开关本来就是关的话，motion 里可能还留着别的窗口/上次会话的停靠态。
            if !dockEnabled { state.resetToFullScreen() }
        }
        .onChange(of: routeID) { route in
            suppressCurrentDrag = false
            // [T-stow-exit-gap] 退出过渡期间由 exitToFullList 收尾，这里不能再
            // activate —— activate(nil) 会 settle(.fullScreen) 把位移清零，
            // 正在滑出的会话会被拉回屏内。
            if exitingRoute != nil, route == nil { return }
            // [T-stow-no-reentry] onChange 发生在视图更新期间，直接改 @Published
            // 的 motion 会重入 SwiftUI 的布局锁（SIGILL）。推迟一个 runloop 再写。
            let isSwap = state.consumeDockedSwapExpectation(for: route)
            DispatchQueue.main.async {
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

    /// 退出到全屏列表：先让位移滑出屏幕，等动画走完才清路由。
    /// 期间 `exitingRoute` 维持列表的停靠宽度，避免同帧跳到全宽。
    private func exitToFullList(route: String) {
        // [T-stow-no-reentry] 整个退出流程都推迟一个 runloop：exitingRoute 是 @State、
        // pushFullyOffscreen 改 @Published，两者在渲染/手势事务里写都会重入
        // SwiftUI 的布局锁（SIGILL）。
        DispatchQueue.main.async {
            exitingRoute = route
            withAnimation(.spring(response: 0.26, dampingFraction: 0.95)) {
                state.pushFullyOffscreen(for: route)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + exitDuration + 0.04) {
                // 期间用户可能已经切到别的路由，只用自己发起的这一次收尾。
                guard exitingRoute == route else { return }
                withAnimation(.spring(response: 0.24, dampingFraction: 0.95)) { exitingRoute = nil }
                onReturnToList(route)
            }
        }
    }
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
    let width: CGFloat
    let height: CGFloat
    let build: () -> Content

    static func == (lhs: StowChatLayer<Content>, rhs: StowChatLayer<Content>) -> Bool {
        lhs.route == rhs.route && lhs.docked == rhs.docked
            && lhs.width == rhs.width && lhs.height == rhs.height
    }

    var body: some View { build() }
}
