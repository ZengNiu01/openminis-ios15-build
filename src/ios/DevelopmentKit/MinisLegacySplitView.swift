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
        detail.simultaneousGesture(DragGesture(minimumDistance: 32).onEnded { value in
            let d = value.translation
            guard UIDevice.current.userInterfaceIdiom == .pad, abs(d.width) >= 72,
                  abs(d.width) > 2 * abs(d.height) else { return }
            withAnimation { columnVisibility = d.width > 0 ? .all : .detailOnly }
        })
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
                slidingDetail.background(LegacyColumnSwitch(visibility: columnVisibility))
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

private struct LegacyColumnSwitch: UIViewControllerRepresentable {
    let visibility: MinisSplitVisibility
    final class Probe: UIViewController {
        var desired: MinisSplitVisibility = .automatic
        func apply() {
            guard let split = splitViewController, !split.isCollapsed, desired != .automatic else { return }
            if split.style == .unspecified {
                split.preferredDisplayMode = desired == .detailOnly ? .secondaryOnly : .oneBesideSecondary
            } else if desired == .detailOnly { split.hide(.primary) }
            else { split.show(.primary) }
        }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); apply() }
    }
    func makeUIViewController(context: Context) -> Probe {
        let p = Probe(); p.view.isUserInteractionEnabled = false; p.view.backgroundColor = .clear; return p
    }
    func updateUIViewController(_ controller: Probe, context: Context) {
        guard controller.desired != visibility else { return }
        controller.desired = visibility
        DispatchQueue.main.async { [weak controller] in controller?.apply() }
    }
}
