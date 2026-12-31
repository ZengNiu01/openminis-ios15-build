// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// [T-stow-dock-toggle] 停靠能力的总开关，位于「设置 › 外观 › 会话停靠」。
///
/// 默认开启（现有体验）。关闭后退回旧逻辑：会话永远整页显示，点列表直接全屏
/// 进入，不再有并排窄条、不再有右滑把会话推进窄条的手势，导航栏里的并排按钮
/// 也一并消失。
enum StowPreferences {
    static let enabledKey = "stow.dockEnabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
}

/// Pure, width-independent state machine for the compact chat/list container.
/// No UIKit, timers, singleton or page-lifecycle callbacks. A drag snapshots its
/// origin once, so the first right swipe can never become a second-tier exit.
struct ChatStowMotion: Equatable {
    static let dockFraction = 0.84

    enum Position: Equatable { case fullScreen, docked }
    enum Effect: Equatable { case none, returnToList }
    // An exit moves the host, never changes the chat's settled presentation.
    // Route alone cannot distinguish two exits separated by A → B → A.
    struct Exit: Equatable {
        let route: String
        let id = UUID()
    }
    private(set) var exit: Exit?

    struct Drag: Equatable {
        let token: UInt64
        let startedDocked: Bool
        let horizontal: Bool
    }

    private(set) var routeID: String?
    private(set) var position: Position = .fullScreen
    private(set) var revealFraction: Double = 0
    private(set) var drag: Drag?
    private var nextDragToken: UInt64 = 0

    var isDocked: Bool { position == .docked }

    mutating func activate(_ route: String?) {
        guard routeID != route else { return }
        routeID = route
        settle(.fullScreen)
    }

    /// A cover closing is not a navigation. Discard its interrupted drag,
    /// not a committed exit (its completion still owns the route).
    mutating func resumeSurface(for route: String?, dockEnabled: Bool) {
        if let exit, exit.route == route { return }
        let keepDock = dockEnabled && route != nil && routeID == route && isDocked
        routeID = route
        settle(keepDock ? .docked : .fullScreen)
    }

    /// Unconditional landing on the full-screen list.
    ///
    /// `activate(nil)` is guarded by "the route actually changed", which is right
    /// for navigation but wrong here: when the path was cleared first the machine
    /// already holds `routeID == nil` while still being docked, and the guard
    /// would leave it there forever.
    mutating func resetToFullScreen() {
        routeID = nil
        settle(.fullScreen)
    }

    mutating func showChat(for route: String) {
        guard routeID == route else { return }
        settle(.fullScreen)
    }

    /// Swap which chat the docked strip shows WITHOUT leaving the docked mode.
    ///
    /// [T-stow-row-tap-expands] A row tap no longer uses this: tapping a session
    /// while docked opens it full screen, like any list tap. The remaining
    /// callers are recovery paths that must keep the mode — a project switch
    /// restoring that project's remembered chat, and a deletion re-pointing the
    /// strip at another chat of the same project.
    mutating func activateKeepingPosition(_ route: String?) {
        routeID = route
        exit = nil
        drag = nil
        revealFraction = position == .docked ? Self.dockFraction : 0
    }

    mutating func toggle(for route: String) {
        guard routeID == route else { return }
        settle(isDocked ? .fullScreen : .docked)
    }

    mutating func changeDrag(for route: String, x: Double, y: Double, width: Double) {
        guard exit == nil, routeID == route, width.isFinite, width > 0,
              x.isFinite, y.isFinite else { return }
        if drag == nil {
            nextDragToken &+= 1
            drag = Drag(token: nextDragToken, startedDocked: isDocked,
                        horizontal: abs(x) > abs(y) * 1.2 && (isDocked || x > 0))
        }
        guard let drag, drag.horizontal else { return }
        let origin = drag.startedDocked ? Self.dockFraction : 0
        // Even a fast/long first swipe is physically capped at the dock point.
        revealFraction = min(Self.dockFraction, max(0, origin + x / width))
    }

    mutating func endDrag(for route: String, x: Double, y: Double,
                          predictedX: Double, width: Double) -> Effect {
        guard routeID == route else { return .none }
        guard let started = drag else { return .none }
        drag = nil
        guard started.horizontal, width.isFinite, width > 0,
              x.isFinite, y.isFinite, predictedX.isFinite else {
            settle(position)
            return .none
        }
        if started.startedDocked {
            // Only a NEW drag that began in docked mode can return to the list.
            if x > 40, abs(y) < abs(x) * 0.8 {
                settle(.docked)
                return .returnToList
            }
            settle(x < -40 && abs(y) < abs(x) * 0.8 ? .fullScreen : .docked)
        } else {
            settle(x > width * 0.25 || predictedX > width * 0.75 ? .docked : .fullScreen)
        }
        return .none
    }

    mutating func cancelDrag(for route: String, token: UInt64? = nil) {
        guard routeID == route, let current = drag else { return }
        if let token, token != current.token { return }
        settle(position)
    }

    mutating func beginExit(_ ticket: Exit) {
        // With docking off, resetToFullScreen() may have detached the route.
        guard exit == nil, routeID == nil || routeID == ticket.route else { return }
        routeID = ticket.route
        drag = nil
        exit = ticket
    }

    // Keep the settled presentation: the router still owns dock expansion.
    mutating func cancelExitForNavigation() {
        guard exit != nil else { return }
        settle(position)
    }

    mutating func finishExit(_ ticket: Exit) {
        guard exit == ticket else { return }
        resetToFullScreen()
    }

    func reveal(for route: String?) -> Double {
        if let exit, exit.route == route { return 1 }
        // DOCKED IS A MODE, NOT A ROUTE. A channel change writes a new route
        // into the container one frame before this machine hears about it; if
        // the offset depended on both matching, that frame rendered at 0 —
        // the chat flashed full screen and then jumped back into the strip.
        // While docked the strip's position is a property of the mode.
        if position == .docked { return revealFraction }
        guard let route, routeID == route else { return 0 }
        return revealFraction
    }

    private mutating func settle(_ target: Position) {
        exit = nil
        position = target
        revealFraction = target == .docked ? Self.dockFraction : 0
        drag = nil
    }
}
