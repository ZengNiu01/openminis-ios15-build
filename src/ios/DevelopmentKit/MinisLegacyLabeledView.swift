import SwiftUI

struct MinisLabeledView<Content: View, Title: View>: View {
    let content: Content
    let title: Title
    init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Title) {
        self.content = content(); self.title = label()
    }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            SwiftUI.LabeledContent { content } label: { title }
        } else {
            HStack(alignment: .firstTextBaseline) {
                title
                Spacer(minLength: 12)
                content.multilineTextAlignment(.trailing)
            }.accessibilityElement(children: .combine)
        }
    }
}
