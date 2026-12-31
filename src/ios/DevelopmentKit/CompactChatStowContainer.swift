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

    // A selection, even of the same ID, supersedes an exit already queued
    // by the leading button or a committed swipe.
    private(set) var exitEpoch: UInt64 = 0

    func cancelExitForNavigation() {
        exitEpoch &+= 1
        update { $0.cancelExitForNavigation() }
    }

    func resumeSurface(for route: String?, dockEnabled: Bool) {
        update { $0.resumeSurface(for: route, dockEnabled: dockEnabled) }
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

/// Register this on the compact destination itself, not on the non-interactive
/// background that caches the title/menu across streaming updates.
struct CompactChatLeadingButton: View {
    let dockEnabled: Bool
    let docked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: dockEnabled ? "sidebar.left" : "chevron.left")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(docked ? Color.accentColor : Color.primary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(dockEnabled ? (docked ? "收起会话列表" : "并排显示会话列表") : "返回会话列表")
    }
}

/// Convert the fixed dragSpace's start point in this window only. The
/// moving chat and its 16% strip are not stable reference frames.
private struct CompactSwipeAnchor: UIViewRepresentable {
    final class Origin {
        weak var anchor: UIView?
        private(set) var allowed = true

        @MainActor func begin(at point: CGPoint) {
            guard UIDevice.current.userInterfaceIdiom == .pad else { return }
            guard let anchor, let window = anchor.window else { allowed = false; return }
            let hit = window.hitTest(anchor.convert(point, to: window), with: nil)
            allowed = allowsChatSidebarSwipe(from: hit)
        }
    }

    let origin: Origin
    func makeUIView(context: Context) -> UIView {
        let anchor = UIView()
        anchor.isUserInteractionEnabled = false
        origin.anchor = anchor
        return anchor
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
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
    let chat: (String, Bool, CompactChatLeadingButton) -> ChatContent
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var dragSpace
    @State private var swipeOrigin = CompactSwipeAnchor.Origin()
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
                if UIDevice.current.userInterfaceIdiom == .pad {
                    CompactSwipeAnchor(origin: swipeOrigin).allowsHitTesting(false)
                }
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
        .onAppear { resumeSurface() }
        .onChange(of: routeID) { route in
            suppressCurrentDrag = false
            // [T-stow-no-reentry] onChange 发生在视图更新期间，直接改 @Published
            // 的 motion 会重入 SwiftUI 的布局锁（SIGILL）。推迟一个 runloop 再写。
            let isSwap = state.consumeDockedSwapExpectation(for: route)
            DispatchQueue.main.async {
                guard currentRoute() == route else { return }
                if let ticket = state.motion.exit, ticket.route == route { return }
                if isSwap {
                    // A row's deferred expansion can win this turn. Don't
                    // clear a fresh drag on the already activated chat.
                    guard state.motion.routeID != route else { return }
                    // Docked "channel change": same mode, different chat in the strip.
                    withAnimation(.stowDamped) {
                        state.activateKeepingPosition(route)
                    }
                } else {
                    state.activate(route)
                }
            }
        }
        .onChange(of: dockEnabled) { _ in resumeSurface() }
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

    // The same container can reappear after a full-screen cover. Do not
    // detach the live route, cancel a new drag, or publish during layout.
    private func resumeSurface() {
        suppressCurrentDrag = gestureActive
        let interrupted = state.motion.drag?.token
        DispatchQueue.main.async {
            guard currentRoute() == routeID else { return }
            if let drag = state.motion.drag, drag.token != interrupted { return }
            state.resumeSurface(for: routeID, dockEnabled: dockEnabled)
        }
    }

    @ViewBuilder
    private func chatSurface(route: String, docked: Bool, width: CGFloat, height: CGFloat) -> some View {
        let leading = CompactChatLeadingButton(dockEnabled: dockEnabled, docked: docked) {
            guard currentRoute() == route, state.motion.exit == nil else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                            to: nil, from: nil, for: nil)
            if dockEnabled {
                withAnimation(.easeInOut(duration: 0.28)) { state.toggle(for: route) }
            } else {
                // Capture the selection epoch now, without a second onChange
                // observer that may be remounting as a child page disappears.
                exitToFullList(route: route)
            }
        }
        let surface = chat(route, docked, leading)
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
            .updating($gestureActive) { value, active, _ in
                if !active { swipeOrigin.begin(at: value.startLocation) }
                active = true
            }
            .onEnded { value in
                guard !dockEnabled, !suppressCurrentDrag, swipeOrigin.allowed,
                      currentRoute() == route else { return }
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
            .updating($gestureActive) { value, active, _ in
                if !active { swipeOrigin.begin(at: value.startLocation) }
                active = true
            }
            .onChanged { value in
                guard dockEnabled else { return }
                guard !suppressCurrentDrag, swipeOrigin.allowed, currentRoute() == route else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    state.changeDrag(for: route, x: Double(value.translation.width),
                                     y: Double(value.translation.height), width: Double(width))
                }
            }
            .onEnded { value in
                guard dockEnabled, swipeOrigin.allowed, currentRoute() == route else {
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
