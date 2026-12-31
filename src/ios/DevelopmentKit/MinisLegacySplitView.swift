import SwiftUI
import UIKit

enum MinisSplitVisibility { case automatic, all, detailOnly, doubleColumn }

/// iOS15 uses NavigationView's native double-column controller, not a fake
/// side-by-side frame. Each column keeps its navigation bar and environment.
struct MinisNavigationSplitView<Sidebar: View, Detail: View>: View {
    @Binding var columnVisibility: MinisSplitVisibility
    let sidebar: Sidebar
    let detail: Detail
    init(columnVisibility: Binding<MinisSplitVisibility>, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
        _columnVisibility = columnVisibility; self.sidebar = sidebar(); self.detail = detail()
    }
    private var slidingDetail: some View {
        detail.background(SplitSidebarSwipe(visibility: $columnVisibility))
    }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            SwiftUI.NavigationSplitView(columnVisibility: Binding<NavigationSplitViewVisibility>(get: {
                switch columnVisibility {
                case .detailOnly: return .detailOnly
                case .automatic: return .automatic
                default: return .all
                }
            }, set: { value in
                columnVisibility = value == .detailOnly ? .detailOnly : (value == .automatic ? .automatic : .all)
            })) {
                sidebar
            } detail: { slidingDetail }
            .navigationSplitViewStyle(.balanced)
        } else {
            NavigationView {
                sidebar
                slidingDetail
            }.navigationViewStyle(.columns)
        }
    }
}

extension View {
    @ViewBuilder func minisNavigationColumnWidth(min: CGFloat, ideal: CGFloat, max: CGFloat) -> some View {
        if #available(iOS 16.0, *) { navigationSplitViewColumnWidth(min: min, ideal: ideal, max: max) }
        else { frame(minWidth: min, idealWidth: ideal, maxWidth: max) }
    }
}

/// Decide only after finger-up. A short flick must have both travel and
/// matching velocity; momentum alone (or a reversal) cannot open the list.
enum SidebarSwipeIntent {
    static func target(x: CGFloat, y: CGFloat, velocityX: CGFloat) -> MinisSplitVisibility? {
        guard x.isFinite, y.isFinite, velocityX.isFinite,
              abs(x) > 2 * abs(y), abs(x) >= 36 else { return nil }
        guard abs(x) >= 72 || (abs(velocityX) >= 480 && x.sign == velocityX.sign) else { return nil }
        return x > 0 ? .all : .detailOnly
    }
}

/// Check the original hit, not the view under the finger after scrolling. A
/// code block/table owns its entire pan, including either end of its range.
@MainActor
func allowsChatSidebarSwipe(from hit: UIView?) -> Bool {
    guard let hit else { return false }
    var responder: UIResponder? = hit
    while let current = responder {
        if current is UIControl || current is UINavigationBar { return false }
        if let text = current as? UITextView, text.isEditable { return false }
        if let scroll = current as? UIScrollView, scroll.isScrollEnabled {
            let inset = scroll.adjustedContentInset
            if scroll.alwaysBounceHorizontal ||
                scroll.contentSize.width + inset.left + inset.right > scroll.bounds.width + 1 {
                return false
            }
        }
        if let nav = current as? UINavigationController {
            return nav.viewControllers.count <= 1 && nav.transitionCoordinator?.isInteractive != true
        }
        responder = current.next
    }
    return true
}

/// Local to the detail host. Do not replace SwiftUI's split delegate, take
/// over its edge gesture, or make a vertical message pan wait for failure.
private struct SplitSidebarSwipe: UIViewControllerRepresentable {
    @Binding var visibility: MinisSplitVisibility

    final class Probe: UIViewController, UIGestureRecognizerDelegate {
        var visibility: Binding<MinisSplitVisibility>?
        private lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(swiped(_:)))
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delegate = self
            return pan
        }()

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard UIDevice.current.userInterfaceIdiom == .pad,
                  let host = navigationController?.view ?? parent?.view,
                  pan.view !== host else { return }
            host.addGestureRecognizer(pan)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            detach()
        }

        func detach() {
            pan.view?.removeGestureRecognizer(pan)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            view.window != nil && view.bounds.contains(touch.location(in: view)) &&
                allowsChatSidebarSwipe(from: touch.view)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let v = pan.velocity(in: view.window)
            return abs(v.x) > 1.25 * abs(v.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        @objc private func swiped(_ sender: UIPanGestureRecognizer) {
            guard sender.state == .ended, let window = view.window, let visibility,
                  splitViewController?.transitionCoordinator?.isInteractive != true else { return }
            let d = sender.translation(in: window)
            guard let target = SidebarSwipeIntent.target(x: d.x, y: d.y, velocityX: sender.velocity(in: window).x),
                  splitViewController?.isCollapsed != true else { return }
            if visibility.wrappedValue != target {
                withAnimation { visibility.wrappedValue = target }
                // The modern, two-way binding normally owns this transition.
                if #available(iOS 16.0, *) { return }
            }

            // NavigationView (iOS 15) has no binding back from the system
            // button/overlay dismissal. Even a repeated .all is an explicit
            // command if UIKit is now showing only the secondary column.
            guard let split = splitViewController else { return }
            let reveal = target == .all
            let hidden = split.displayMode == .secondaryOnly
            guard hidden == reveal else { return }
            if split.style == .unspecified {
                let mode: UISplitViewController.DisplayMode = reveal ? .oneBesideSecondary : .secondaryOnly
                if split.preferredDisplayMode == mode { split.preferredDisplayMode = .automatic }
                split.preferredDisplayMode = mode
            } else if reveal {
                split.show(.primary)
            } else {
                split.hide(.primary)
            }
        }
    }

    func makeUIViewController(context: Context) -> Probe {
        let probe = Probe()
        probe.view.isUserInteractionEnabled = false
        probe.view.backgroundColor = .clear
        return probe
    }

    func updateUIViewController(_ controller: Probe, context: Context) {
        controller.visibility = $visibility
    }

    static func dismantleUIViewController(_ controller: Probe, coordinator: ()) {
        controller.detach()
    }
}
