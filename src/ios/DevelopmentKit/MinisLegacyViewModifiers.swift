import SwiftUI
import UIKit

enum MinisScrollIndicatorVisibility { case automatic, visible, hidden, never }
extension View {
    @ViewBuilder func minisAutocorrectionDisabled(_ disabled: Bool = true) -> some View {
        if #available(iOS 16.0, *) { autocorrectionDisabled(disabled) }
        else { disableAutocorrection(disabled) }
    }
    @ViewBuilder func minisScrollIndicators(_ visibility: MinisScrollIndicatorVisibility) -> some View {
        if #available(iOS 16.0, *) {
            scrollIndicators(visibility == .hidden || visibility == .never ? .hidden : visibility == .visible ? .visible : .automatic)
        } else {
            background(MinisLegacyScrollIndicator(visible: visibility != .hidden && visibility != .never).frame(width: 0, height: 0))
        }
    }
}
private struct MinisLegacyScrollIndicator: UIViewRepresentable {
    let visible: Bool
    func makeUIView(context: Context) -> UIView { UIView(frame: .zero) }
    func updateUIView(_ view: UIView, context: Context) {
        DispatchQueue.main.async { [weak view] in
            var parent = view?.superview
            while let value = parent {
                if let scroll = value as? UIScrollView {
                    scroll.showsVerticalScrollIndicator = visible
                    scroll.showsHorizontalScrollIndicator = visible
                    return
                }
                parent = value.superview
            }
        }
    }
}
