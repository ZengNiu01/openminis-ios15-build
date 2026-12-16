import SwiftUI
import UIKit

struct MinisMultilineTextField: View {
    let title: String
    @Binding var text: String
    let axis: Axis
    init(_ title: String, text: Binding<String>, axis: Axis) {
        self.title = title; _text = text; self.axis = axis
    }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) { TextField(title, text: $text, axis: axis) }
        else {
            TextEditor(text: $text)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty && !title.isEmpty {
                        Text(LocalizedStringKey(title)).foregroundColor(.secondary)
                            .padding(.horizontal, 5).padding(.top, 8).allowsHitTesting(false)
                    }
                }
                .frame(minHeight: axis == .vertical ? 44 : 32)
        }
    }
}

enum MinisKeyboardDismissMode { case immediately, interactively, never, automatic }
extension View {
    @ViewBuilder func minisFullWidthListSeparator() -> some View {
        if #available(iOS 16.0, *) { alignmentGuide(.listRowSeparatorLeading) { _ in 0 } }
        else { self }
    }
    @ViewBuilder func minisMultilineLimit(_ range: ClosedRange<Int>) -> some View {
        if #available(iOS 16.0, *) { lineLimit(range) }
        else { frame(minHeight: CGFloat(range.lowerBound) * 20, maxHeight: CGFloat(range.upperBound) * 24) }
    }
    @ViewBuilder func minisScrollDismissesKeyboard(_ mode: MinisKeyboardDismissMode) -> some View {
        if #available(iOS 16.0, *) {
            scrollDismissesKeyboard(mode == .immediately ? .immediately : mode == .interactively ? .interactively : mode == .never ? .never : .automatic)
        } else { background(MinisLegacyKeyboardDismiss(mode: mode).frame(width: 0, height: 0)) }
    }
}
private struct MinisLegacyKeyboardDismiss: UIViewRepresentable {
    let mode: MinisKeyboardDismissMode
    func makeUIView(context: Context) -> UIView { UIView(frame: .zero) }
    func updateUIView(_ view: UIView, context: Context) {
        DispatchQueue.main.async { [weak view] in
            var current = view?.superview
            while let parent = current {
                if let scroll = parent as? UIScrollView {
                    scroll.keyboardDismissMode = mode == .immediately ? .onDrag : mode == .interactively ? .interactive : .none
                    return
                }
                current = parent.superview
            }
        }
    }
}
