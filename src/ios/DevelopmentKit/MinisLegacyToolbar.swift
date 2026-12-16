import SwiftUI
import UIKit

enum MinisToolbarPlacement { case navigationBar }

private struct MinisLegacyBarAppearance: UIViewControllerRepresentable {
    let color: UIColor?
    let visible: Bool
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.color = color; controller.visible = visible; controller.apply()
    }
    final class Controller: UIViewController {
        var color: UIColor?
        var visible = true
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); apply() }
        func apply() {
            guard let bar = navigationController?.navigationBar else { return }
            let appearance = UINavigationBarAppearance()
            if visible { appearance.configureWithDefaultBackground() } else { appearance.configureWithTransparentBackground() }
            if let color { appearance.backgroundColor = color }
            bar.standardAppearance = appearance
            bar.scrollEdgeAppearance = appearance
            bar.compactAppearance = appearance
        }
    }
}
extension View {
    @ViewBuilder func minisToolbarBackground(_ color: Color, for placement: MinisToolbarPlacement) -> some View {
        if #available(iOS 16.0, *) { toolbarBackground(color, for: .navigationBar) }
        else { background(MinisLegacyBarAppearance(color: UIColor(color), visible: true).frame(width: 0, height: 0)) }
    }
    @ViewBuilder func minisToolbarBackground(_ material: Material, for placement: MinisToolbarPlacement) -> some View {
        if #available(iOS 16.0, *) { toolbarBackground(material, for: .navigationBar) }
        else { background(MinisLegacyBarAppearance(color: nil, visible: true).frame(width: 0, height: 0)) }
    }
    @ViewBuilder func minisToolbarBackground(_ visibility: MinisPresentationVisibility, for placement: MinisToolbarPlacement) -> some View {
        if #available(iOS 16.0, *) { toolbarBackground(visibility == .hidden ? .hidden : .visible, for: .navigationBar) }
        else { background(MinisLegacyBarAppearance(color: nil, visible: visibility != .hidden).frame(width: 0, height: 0)) }
    }
}
