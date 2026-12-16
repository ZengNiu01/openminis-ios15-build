import SwiftUI
import UIKit

/// Explicit names avoid shadowing SDK declarations. The iOS15 branch preserves
/// the same label/value content and VoiceOver grouping as the modern control.
struct MinisLabeledContent<Content: View>: View {
    private let title: String
    private let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.content = content()
    }
    init(_ title: String, value: String) where Content == Text {
        self.title = title; self.content = Text(value)
    }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            SwiftUI.LabeledContent { content } label: { Text(LocalizedStringKey(title)) }
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(LocalizedStringKey(title))
                Spacer(minLength: 12)
                content.foregroundColor(.secondary).multilineTextAlignment(.trailing)
            }.accessibilityElement(children: .combine)
        }
    }
}

/// System activity sharing works on iOS15, including a real iPad popover anchor.
/// The sheet stays attached to this button rather than a global foreground VC.
struct MinisShareLink<Label: View>: View {
    let item: URL
    private let label: Label
    @State private var showing = false
    init(item: URL, @ViewBuilder label: () -> Label) { self.item = item; self.label = label() }
    init(_ title: String, item: URL) where Label == Text { self.item = item; label = Text(title) }
    init(item: URL) where Label == SwiftUI.Label<Text, Image> {
        self.item = item; label = SwiftUI.Label("Share", systemImage: "square.and.arrow.up")
    }
    var body: some View {
        Button { showing = true } label: { label }
            .sheet(isPresented: $showing) { MinisLegacyActivitySheet(item: item) }
    }
}

private struct MinisLegacyActivitySheet: UIViewControllerRepresentable {
    let item: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [item], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) { }
}


extension View {
    /// Keep every action on iOS 15; custom SwiftUI previews require iOS 16.
    @ViewBuilder func minisContextMenu<MenuItems: View, Preview: View>(
        @ViewBuilder menuItems: () -> MenuItems,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        if #available(iOS 16.0, *) {
            contextMenu(menuItems: menuItems, preview: preview)
        } else {
            contextMenu(menuItems: menuItems)
        }
    }
}
