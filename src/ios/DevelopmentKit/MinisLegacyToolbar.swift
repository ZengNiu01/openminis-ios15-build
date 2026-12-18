import SwiftUI
import UIKit

enum MinisToolbarPlacement { case navigationBar }

private struct MinisLegacyBarAppearance: UIViewControllerRepresentable {
    let color: UIColor?
    let visible: Bool
    /// When true the bar keeps the system's own background material. When
    /// false it paints only `color` over whatever is behind it.
    ///
    /// This matters for the wallpaper: `configureWithDefaultBackground()` (and
    /// SwiftUI's `toolbarBackground(_ color:)`, which wraps it) installs a
    /// UIBlurEffect, so the wallpaper under the bar is frosted and darkened no
    /// matter how transparent the colour is. Dropping the effect is the only
    /// way for the image to read clearly through the bar.
    var blurred: Bool = true

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.color = color
        controller.visible = visible
        controller.blurred = blurred
        controller.apply()
    }
    final class Controller: UIViewController {
        var color: UIColor?
        var visible = true
        var blurred = true
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); apply() }

        /// SwiftUI owns the bar and can install its own appearance again when
        /// the view graph rebuilds or the bar's scroll-edge state flips. Without
        /// this, the blur would come back after the first rebuild and the
        /// wallpaper would be frosted again. Only checked when we asked for no
        /// material, and only rewritten when the material actually returned, so
        /// a steady bar costs one nil check per layout pass.
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard !blurred else { return }
            guard let bar = navigationController?.navigationBar else { return }
            if bar.standardAppearance.backgroundEffect != nil
                || bar.scrollEdgeAppearance?.backgroundEffect != nil
                || bar.compactAppearance?.backgroundEffect != nil {
                apply()
            }
        }

        func apply() {
            guard let bar = navigationController?.navigationBar else { return }
            let appearance = UINavigationBarAppearance()
            if !visible || !blurred {
                // Transparent = no background effect, no colour, no shadow.
                // A colour applied after this is the only thing painted.
                appearance.configureWithTransparentBackground()
            } else {
                appearance.configureWithDefaultBackground()
            }
            if let color { appearance.backgroundColor = color }
            // A hairline under the bar would draw a visible edge across the
            // wallpaper even when the fill itself is transparent.
            appearance.shadowColor = .clear
            bar.standardAppearance = appearance
            bar.scrollEdgeAppearance = appearance
            bar.compactAppearance = appearance
            bar.isTranslucent = true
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

    /// Paint the bar with `color` and no system material, on every iOS the app
    /// runs on. Used where the wallpaper must stay visible behind the bar.
    func minisClearToolbarBackground(_ color: Color) -> some View {
        background(MinisLegacyBarAppearance(color: UIColor(color), visible: true, blurred: false)
            .frame(width: 0, height: 0))
    }
}
