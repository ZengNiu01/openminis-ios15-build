#!/usr/bin/env swift
// [T-stow-single-state-machine] Regressions this pins, in order of the field
// reports that produced them:
//
//  1. First right swipe jumped straight back to the session list. The chat
//     page ran TWO simultaneous recognizers (12pt and 24pt); the first one's
//     onChanged published stowed=true, so the 24pt one's onEnded saw "already
//     docked" and dismissed the page.
//  2. Dragging right left the list side blank. Nothing told the list to reveal
//     before the finger lifted.
//  3. "The icon turned blue but nothing moved." The page also tried to shrink
//     its own frame; the hosting view's UIKit background and navigation bar do
//     not follow a SwiftUI frame, so the list stayed covered.
//  4. Rotation / window resize kept pixel offsets computed for the old width.
//
// The state machine below is pure: no UIKit, no timer, no singleton.
// Run: swift ChatStowMotionTests.swift
import Foundation

var failures = 0
func check(_ label: String, _ ok: Bool) {
    if ok { print("  ✅ \(label)") } else { print("  ❌ \(label)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(b), got \(a)"); failures += 1 }
}
func near(_ a: Double, _ b: Double, _ tol: Double = 0.0001) -> Bool { abs(a - b) <= tol }

let W = 390.0
let dock = ChatStowMotion.dockFraction          // 0.84
let dockedX = -dock * W                          // chat sits WITH the offset, not against 62pt
let capped = ChatStowMotion.Position.docked
func motion(_ route: String = "S") -> ChatStowMotion {
    var m = ChatStowMotion(); m.activate(route); return m
}

print("▶️  1. a first right swipe always lands on the dock, never past it")
do {
    var m = motion()
    m.changeDrag(for: "S", x: 400, y: 0, width: W)
    check("dragging past the dock point is capped at it", near(m.revealFraction, dock))
    let effect = m.endDrag(for: "S", x: 300, y: 0, predictedX: 900, width: W)
    checkEq("no exit effect on the first drag", effect, .none)
    checkEq("position", m.position, .docked)
}

print("\n▶️  2. a fast/long swipe is not a second-tier exit")
do {
    var m = motion()
    m.changeDrag(for: "S", x: 20, y: 0, width: W)
    _ = m.endDrag(for: "S", x: 380, y: 0, predictedX: 1200, width: W)
    checkEq("still only docked", m.position, .docked)
    check("still showing the chat", m.isDocked)
}

print("\n▶️  3. small movement snaps back to full screen")
do {
    var m = motion()
    m.changeDrag(for: "S", x: 40, y: 0, width: W)
    check("list reveals during the drag", near(m.revealFraction, 40 / W))
    _ = m.endDrag(for: "S", x: 40, y: 0, predictedX: 50, width: W)
    checkEq("back to full screen", m.position, .fullScreen)
    checkEq("nothing revealed", m.revealFraction, 0)
}

print("\n▶️  4. docked: a NEW right drag returns to the list; a left drag expands")
do {
    var m = motion()
    m.changeDrag(for: "S", x: 400, y: 0, width: W)
    _ = m.endDrag(for: "S", x: 400, y: 0, predictedX: 400, width: W)
    checkEq("docked first", m.position, capped)

    m.changeDrag(for: "S", x: 10, y: 0, width: W)
    check("a docked drag starts from the dock point", m.revealFraction >= dock)
    check("…and is still capped", m.revealFraction <= 1)
    let effect = m.endDrag(for: "S", x: 60, y: 0, predictedX: 90, width: W)
    checkEq("second right drag requests the list", effect, .returnToList)
    checkEq("…and keeps the dock point while leaving", m.position, capped)

    var m2 = motion()
    m2.changeDrag(for: "S", x: 400, y: 0, width: W)
    _ = m2.endDrag(for: "S", x: 400, y: 0, predictedX: 400, width: W)
    m2.changeDrag(for: "S", x: -60, y: 0, width: W)
    _ = m2.endDrag(for: "S", x: -60, y: 0, predictedX: -90, width: W)
    checkEq("docked left drag expands", m2.position, .fullScreen)
}

print("\n▶️  5. taps: toggle, expand-from-dock, and route gating")
do {
    var m = motion()
    m.toggle(for: "S"); checkEq("toggle docks", m.position, capped)
    m.showChat(for: "S"); checkEq("tap expands", m.position, .fullScreen)
    m.toggle(for: "S")
    m.toggle(for: "S"); checkEq("toggle twice is full again", m.position, .fullScreen)
    m.toggle(for: "OTHER")
    checkEq("another route cannot dock this one", m.position, .fullScreen)
    checkEq("…and reveals nothing for it", m.reveal(for: "OTHER"), 0)
}

print("\n▶️  6. switching routes cannot inherit the previous chat's dock")
do {
    var m = motion("A")
    m.toggle(for: "A")
    checkEq("A docked", m.position, capped)
    m.activate("B")
    checkEq("B opens full screen", m.position, .fullScreen)
    m.activate(nil)
    checkEq("back to the list", m.position, .fullScreen)
}

print("\n▶️  6b. docked recovery still swaps in place (a row tap now expands)")
do {
    var m = motion("A")
    m.toggle(for: "A")
    checkEq("A docked", m.position, capped)
    // [T-stow-row-tap-expands] This helper is no longer a row-tap path; it is
    // what a project switch and a deletion use to keep the mode.
    m.activateKeepingPosition("B")
    checkEq("B in the strip", m.routeID, "B")
    checkEq("…still docked", m.position, capped)
    check("…still revealing the list", near(m.revealFraction, dock))
    m.activateKeepingPosition("C")
    checkEq("swapping again keeps it", m.position, capped)
    checkEq("…and carries the newer chat", m.routeID, "C")
    let before = m
    m.activateKeepingPosition("C")
    check("re-applying the same route is idempotent", m == before)
    // A row tap expands the docked chat — the same thing tapping the strip does.
    m.showChat(for: "C")
    checkEq("opening the docked chat expands it", m.position, .fullScreen)

    // The offset belongs to the MODE. A route the machine has not seen yet must
    // still render at the dock point, or the swap flashes full screen.
    var d = motion("A")
    d.toggle(for: "A")
    check("docked reveal is the dock point", near(d.reveal(for: "A"), dock))
    check("…even for a route not yet applied", near(d.reveal(for: "B"), dock))
    check("…and with no route at all", near(d.reveal(for: nil), dock))
    d.showChat(for: "A")
    check("full screen reveals nothing for a foreign route", d.reveal(for: "B") == 0)
    check("…and nothing for no route", d.reveal(for: nil) == 0)
}

print("\n▶️  7. vertical drags never move the chat")
do {
    var m = motion()
    m.changeDrag(for: "S", x: 20, y: 200, width: W)
    checkEq("no reveal", m.revealFraction, 0)
    let effect = m.endDrag(for: "S", x: 20, y: 200, predictedX: 20, width: W)
    checkEq("no effect", effect, .none)
    checkEq("still full screen", m.position, .fullScreen)
}

print("\n▶️  8. left drag on a full-screen chat is ignored (no negative reveal)")
do {
    var m = motion()
    m.changeDrag(for: "S", x: -120, y: 0, width: W)
    checkEq("clamped at zero", m.revealFraction, 0)
}

print("\n▶️  9. a cancelled drag restores the settled point, but a stale token cannot")
do {
    var m = motion()
    m.toggle(for: "S")
    m.changeDrag(for: "S", x: -100, y: 0, width: W)
    let token = m.drag?.token
    m.cancelDrag(for: "S", token: 999_999)
    check("stale token is ignored", m.drag != nil)
    m.cancelDrag(for: "S", token: token)
    check("real token restores", m.drag == nil)
    checkEq("…to the dock point", m.position, capped)
}

print("\n▶️  10. rotation: the geometry ratio survives a different width")
do {
    var m = motion()
    m.changeDrag(for: "S", x: 800, y: 0, width: 844)   // landscape
    check("capped by ratio, not by 844pt", near(m.revealFraction, dock))
    _ = m.endDrag(for: "S", x: 800, y: 0, predictedX: 800, width: 844)
    checkEq("docked in landscape too", m.position, capped)
}

print("\n▶️  11. degenerate geometry is refused")
do {
    var m = motion()
    m.changeDrag(for: "S", x: 100, y: 0, width: 0)
    checkEq("zero width", m.revealFraction, 0)
    let effect = m.endDrag(for: "S", x: 100, y: 0, predictedX: 100, width: 0)
    checkEq("endDrag with zero width", effect, .none)
    checkEq("still settled", m.position, .fullScreen)
}

// A child may disappear before or after the next-main-turn exit begins.
for covered in [false, true] {
    var m = motion("A")
    if covered { m.resumeSurface(for: "A", dockEnabled: false) }
    let ticket = ChatStowMotion.Exit(route: "A")
    m.beginExit(ticket)
    if covered { m.resumeSurface(for: "A", dockEnabled: false) }
    check("back retains its ticket, child=\(covered)", m.exit == ticket && m.reveal(for: "A") == 1)
    m.finishExit(ticket)
    check("back lands once, child=\(covered)", m.exit == nil && m.routeID == nil)
}
do {
    var m = motion()
    m.changeDrag(for: "S", x: 88, y: 1, width: W)
    m.resumeSurface(for: "S", dockEnabled: true)
    check("covered partial swipe cancels", m.drag == nil && m.revealFraction == 0)
    checkEq("old release cannot exit", m.endDrag(for: "S", x: 200, y: 0, predictedX: 390, width: W), .none)
    m.toggle(for: "S")
    m.resumeSurface(for: "S", dockEnabled: true)
    check("settled dock survives cover", m.isDocked && m.revealFraction == dock)
    m.resumeSurface(for: "S", dockEnabled: false)
    check("disabled dock leaves a live route without a strip", m.routeID == "S" && !m.isDocked && m.revealFraction == 0)
    m.beginExit(ChatStowMotion.Exit(route: "S"))
    m.resumeSurface(for: "B", dockEnabled: false)
    check("new route never inherits an exit", m.exit == nil && m.routeID == "B")
}

// A notification can reselect the chat while its old exit is in flight.
for docked in [false, true] {
    var m = ChatStowMotion()
    m.activate("notice")
    if docked { m.toggle(for: "notice") }
    let stale = ChatStowMotion.Exit(route: "notice")
    m.beginExit(stale)
    m.cancelExitForNavigation()
    m.finishExit(stale)
    check("reselection keeps route and presentation",
          m.exit == nil && m.routeID == "notice" && m.isDocked == docked)
    check("stale completion leaves no outgoing offset",
          m.reveal(for: "notice") == (docked ? ChatStowMotion.dockFraction : 0))
    let fresh = ChatStowMotion.Exit(route: "notice")
    m.beginExit(fresh)
    m.finishExit(stale)
    check("new exit survives the interrupted completion", m.exit == fresh)
}

print("\n▶️  12. committed exits are not dock toggles")
do {
    var m = ChatStowMotion() // dock preference off, route not yet attached
    let first = ChatStowMotion.Exit(route: "A")
    let second = ChatStowMotion.Exit(route: "A")
    m.beginExit(first)
    check("whole page leaves from detached state", m.reveal(for: "A") == 1 && !m.isDocked)
    check("new chat cannot inherit the exit offset", m.reveal(for: "B") == 0)
    m.beginExit(second)
    m.changeDrag(for: "A", x: 200, y: 0, width: W)
    check("duplicate exit and drag ignored", m.exit == first && m.drag == nil)
    m.activate("B")
    m.beginExit(first)
    check("foreign exit rejected", m.exit == nil && m.routeID == "B")
    m.activate("A")
    m.toggle(for: "A")
    m.beginExit(second)
    check("docked slide keeps its real mode", m.isDocked && m.reveal(for: "A") == 1)
    m.finishExit(first)
    check("old completion rejected even on A again", m.exit == second)
    m.finishExit(second)
    check("settle once without an offset leak", m.exit == nil && !m.isDocked && m.revealFraction == 0)
    m.activate("B")
    m.finishExit(second)
    check("watchdog cannot pop the next route", m.routeID == "B")
    m.beginExit(ChatStowMotion.Exit(route: "B"))
    m.activateKeepingPosition("C")
    check("a project swap supersedes the exit", m.exit == nil && m.routeID == "C")
}

print("\n▶️  13. source guard: the chat page owns no offset/gesture machinery")
do {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let page = (try? String(contentsOf: here.appendingPathComponent(
        "Views/Chat/AIChatView/AIChatView.swift"), encoding: .utf8)) ?? ""
    let code = page.components(separatedBy: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
    check("no swipeBackOffset", !code.contains("swipeBackOffset"))
    check("no per-page stow width", !code.contains("stowFraction"))
    check("no ChatStowState singleton", !code.contains("ChatStowState.shared"))
    check("no UIScreen width for stow", !code.contains("UIScreen.main.bounds.width"))
    let container = (try? String(contentsOf: here.appendingPathComponent(
        "DevelopmentKit/CompactChatStowContainer.swift"), encoding: .utf8)) ?? ""
    let content = (try? String(contentsOf: here.appendingPathComponent(
        "Views/ContentView/ContentView.swift"), encoding: .utf8)) ?? ""
    let navigation = (try? String(contentsOf: here.appendingPathComponent(
        "Views/ContentView/ContentView+Navigation.swift"), encoding: .utf8)) ?? ""
    // [T-stow-docked-swap] 停靠态点另一个会话：先在窄条里换台，再自动展开成全屏。
    check("a docked row tap swaps the strip first",
          navigation.contains("stowState.expectDockedSwap(to: id)")
          && navigation.contains("func expandDockedChat("))
    check("…then expands automatically once the swap has landed",
          navigation.contains("func autoExpandAfterDockedSwap(")
          && navigation.contains("stowState.motion.routeID == id"))
    check("…by settling the docked chat to full screen",
          navigation.contains("stowState.showChat(for: id)"))
    check("re-tapping the current row does nothing",
          navigation.contains("if compactChatRouteID == id {") && navigation.contains("return"))
    check("one project-switch path shared by both entry points",
          content.contains("func applyProjectSwitch()"))
    check("the notification receiver no longer blanks the path unconditionally",
          !content.contains("selectedSessionId = nil; currentStackSessionId = nil; navigationPath = MinisNavigationPath()")
          || content.components(separatedBy: "navigationPath = MinisNavigationPath()").count <= 3)
    check("a project switch restores the remembered chat",
          content.contains("dockedChatForProject(developmentWorkspace.selectedProjectID)"))
    check("…and preserves the dock", content.contains("stowState.expectDockedSwap(to: target)"))
    // 1.15.36 moved the fallback off `displaySessions` (which is filtered by the
    // CURRENT project and can be empty mid-switch) onto the full `sessions`.
    check("…with a first-session fallback",
          content.contains("sessions.first { session in"))
    check("every route remembers itself per project",
          content.contains("StowLastSessionMemory.remember(route,"))
    // A project with no session at all has nothing to dock.
    check("an empty project leaves the docked mode",
          content.contains("exitDockToFullList()"))

    let layout = (try? String(contentsOf: here.appendingPathComponent(
        "Views/ContentView/ContentView+Layout.swift"), encoding: .utf8)) ?? ""
    let actions = (try? String(contentsOf: here.appendingPathComponent(
        "Views/ContentView/ContentView+SessionActions.swift"), encoding: .utf8)) ?? ""
    check("a deleted route is pruned from the path", layout.contains("func pruneDeletedRoutes("))
    check("no chat left → full-screen list", layout.contains("func exitDockToFullList()"))
    check("pruning is unconditional about the dock",
          layout.contains("stowState.resetToFullScreen()"))
    check("deleting the docked chat prunes its route",
          actions.contains("pruneDeletedRoutes([session.id])"))
    check("bulk delete prunes every removed route",
          actions.contains("pruneDeletedRoutes(ids)"))
    check("deleted elsewhere prunes as well",
          actions.components(separatedBy: "pruneDeletedRoutes(ids)").count >= 2)
    check("container sizes the whole list host", container.contains("frame(width: listWidth"))
    check("chat and list are siblings, not nested", container.contains("ZStack(alignment: .leading)"))
}

print("\n\(failures == 0 ? "✅ all checks passed" : "❌ \(failures) failure(s)")")
exit(failures == 0 ? 0 : 1)