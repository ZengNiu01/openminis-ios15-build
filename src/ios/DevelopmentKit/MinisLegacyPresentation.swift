import SwiftUI
import UIKit

enum MinisPresentationDetent: Hashable {
    case medium, large
    case fraction(CGFloat)
    case height(CGFloat)
    @available(iOS 16.0, *) var modern: PresentationDetent {
        switch self {
        case .medium: return .medium
        case .large: return .large
        case .fraction(let value): return .fraction(value)
        case .height(let value): return .height(value)
        }
    }
}
enum MinisPresentationVisibility { case automatic, visible, hidden }

private struct MinisLegacySheetConfiguration: UIViewControllerRepresentable {
    let detents: Set<MinisPresentationDetent>
    let grabber: Bool?
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.detents = detents; controller.grabber = grabber; controller.apply()
    }
    final class Controller: UIViewController {
        var detents: Set<MinisPresentationDetent> = []
        var grabber: Bool?
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); apply() }
        func apply() {
            var current: UIViewController? = self
            while let value = current {
                if let sheet = value.sheetPresentationController {
                    // iOS15 supports native medium/large; custom sizes expand to
                    // medium or large so all controls remain reachable.
                    if !detents.isEmpty {
                        let medium = detents.contains(.medium) || detents.contains { if case .fraction(let value) = $0 { return value <= 0.5 }; if case .height(let value) = $0 { return value <= 400 }; return false }
                        let large = detents.contains(.large) || detents.contains { if case .fraction(let value) = $0 { return value > 0.5 }; if case .height(let value) = $0 { return value > 400 }; return false }
                        sheet.detents = medium && large ? [.medium(), .large()] : (medium ? [.medium()] : [.large()])
                    }
                    if let grabber { sheet.prefersGrabberVisible = grabber }
                    return
                }
                current = value.parent
            }
        }
    }
}

extension View {
    @ViewBuilder func minisPresentationDetents(_ detents: Set<MinisPresentationDetent>) -> some View {
        if #available(iOS 16.0, *) { presentationDetents(Set(detents.map(\.modern))) }
        else { background(MinisLegacySheetConfiguration(detents: detents, grabber: nil).frame(width: 0, height: 0)) }
    }
    @ViewBuilder func minisPresentationDetents(_ detents: Set<MinisPresentationDetent>, selection: Binding<MinisPresentationDetent>) -> some View {
        if #available(iOS 16.0, *) {
            presentationDetents(Set(detents.map(\.modern)), selection: Binding(get: { selection.wrappedValue.modern }, set: { native in
                if let match = detents.first(where: { $0.modern == native }) { selection.wrappedValue = match }
            }))
        } else { background(MinisLegacySheetConfiguration(detents: detents, grabber: true).frame(width: 0, height: 0)) }
    }
    @ViewBuilder func minisPresentationDragIndicator(_ visibility: MinisPresentationVisibility) -> some View {
        if #available(iOS 16.0, *) {
            presentationDragIndicator(visibility == .visible ? .visible : visibility == .hidden ? .hidden : .automatic)
        } else { background(MinisLegacySheetConfiguration(detents: [], grabber: visibility == .visible).frame(width: 0, height: 0)) }
    }
    @ViewBuilder func minisScrollContentBackground(_ visibility: MinisPresentationVisibility) -> some View {
        if #available(iOS 16.0, *) { scrollContentBackground(visibility == .hidden ? .hidden : .visible) }
        else { self }
    }
}
