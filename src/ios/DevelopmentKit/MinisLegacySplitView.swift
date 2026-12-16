import SwiftUI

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
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            SwiftUI.NavigationSplitView {
                sidebar
            } detail: { detail }
        } else {
            NavigationView {
                sidebar
                detail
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
