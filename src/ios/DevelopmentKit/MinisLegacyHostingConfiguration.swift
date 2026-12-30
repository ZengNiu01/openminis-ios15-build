import SwiftUI
import UIKit

/// Real UIContentConfiguration hosting on iOS15. Each cell owns a hosting
/// controller; containment is added/removed with the cell's responder hierarchy.
struct MinisHostingConfiguration<Content: View>: UIContentConfiguration {
    let content: Content
    var minimum = CGSize.zero
    var insets = UIEdgeInsets.zero
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    func minSize(width: CGFloat, height: CGFloat) -> Self {
        var copy = self; copy.minimum = CGSize(width: width, height: height); return copy
    }
    func margins(_ edges: Edge.Set, _ value: CGFloat) -> Self {
        var copy = self
        if edges.contains(.top) { copy.insets.top = value }
        if edges.contains(.bottom) { copy.insets.bottom = value }
        if edges.contains(.leading) { copy.insets.left = value }
        if edges.contains(.trailing) { copy.insets.right = value }
        return copy
    }
    func makeContentView() -> UIView & UIContentView {
        if #available(iOS 16.0, *) {
            return UIHostingConfiguration { content }
                .minSize(width: minimum.width, height: minimum.height)
                .margins(.top, insets.top).margins(.bottom, insets.bottom)
                .margins(.leading, insets.left).margins(.trailing, insets.right)
                .makeContentView()
        }
        return MinisHostingContentView(configuration: self)
    }
    func updated(for state: UIConfigurationState) -> Self { self }
}

private final class MinisHostingContentView<Content: View>: UIView, UIContentView {
    private var stored: MinisHostingConfiguration<Content>
    private let host: UIHostingController<Content>
    private var constraintsToEdges: [NSLayoutConstraint] = []
    var configuration: UIContentConfiguration {
        get { stored }
        set {
            guard let value = newValue as? MinisHostingConfiguration<Content> else { return }
            let marginsChanged = stored.insets != value.insets
            stored = value; host.rootView = value.content
            if marginsChanged { configureEdges() }
            invalidateIntrinsicContentSize(); host.view.invalidateIntrinsicContentSize()
        }
    }
    init(configuration: MinisHostingConfiguration<Content>) {
        stored = configuration; host = UIHostingController(rootView: configuration.content)
        super.init(frame: .zero)
        backgroundColor = .clear; host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view); configureEdges()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func configureEdges() {
        NSLayoutConstraint.deactivate(constraintsToEdges)
        constraintsToEdges = [host.view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: stored.insets.left),
                             host.view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -stored.insets.right),
                             host.view.topAnchor.constraint(equalTo: topAnchor, constant: stored.insets.top),
                             host.view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -stored.insets.bottom)]
        NSLayoutConstraint.activate(constraintsToEdges)
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            if host.parent != nil { host.willMove(toParent: nil); host.removeFromParent() }
            return
        }
        var responder: UIResponder? = superview
        while let current = responder {
            if let parent = current as? UIViewController {
                if host.parent !== parent {
                    host.willMove(toParent: nil); host.removeFromParent()
                    parent.addChild(host); host.didMove(toParent: parent)
                }
                break
            }
            responder = current.next
        }
    }
    private var lastWidth: CGFloat = 0
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 1, abs(lastWidth - bounds.width) >= 0.5 {
            lastWidth = bounds.width
            host.view.invalidateIntrinsicContentSize()
            invalidateIntrinsicContentSize()
        }
    }
    override var intrinsicContentSize: CGSize {
        let width = bounds.width > 0 ? bounds.width : (superview?.bounds.width ?? 0)
        guard width > 1 else { return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric) }
        let size = host.sizeThatFits(in: CGSize(width: max(0, width - stored.insets.left - stored.insets.right), height: .greatestFiniteMagnitude))
        return CGSize(width: UIView.noIntrinsicMetric,
                      height: max(stored.minimum.height, size.height + stored.insets.top + stored.insets.bottom))
    }
    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
                                         verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
        let size = host.sizeThatFits(in: CGSize(width: max(0, targetSize.width - stored.insets.left - stored.insets.right), height: .greatestFiniteMagnitude))
        return CGSize(width: targetSize.width, height: max(stored.minimum.height, size.height + stored.insets.top + stored.insets.bottom))
    }
}
