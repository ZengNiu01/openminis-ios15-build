import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Explicit compatibility names avoid shadowing newer SDK declarations.
struct MinisAnyShape: Shape {
    private let makePath: (CGRect) -> Path
    init<S: Shape>(_ shape: S) { makePath = { shape.path(in: $0) } }
    func path(in rect: CGRect) -> Path { makePath(rect) }
}

/// The existing folder/tool surfaces only use fixed corner radii.
struct MinisUnevenRoundedRectangle: Shape {
    var topLeadingRadius: CGFloat = 0
    var bottomLeadingRadius: CGFloat = 0
    var bottomTrailingRadius: CGFloat = 0
    var topTrailingRadius: CGFloat = 0
    var style: RoundedCornerStyle = .continuous
    func path(in r: CGRect) -> Path {
        let limit = max(0, min(r.width, r.height) / 2)
        let tl = min(max(0, topLeadingRadius), limit), tr = min(max(0, topTrailingRadius), limit)
        let bl = min(max(0, bottomLeadingRadius), limit), br = min(max(0, bottomTrailingRadius), limit)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + tl, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + tr), control: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br))
        p.addQuadCurve(to: CGPoint(x: r.maxX - br, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + bl, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - bl), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + tl))
        p.addQuadCurve(to: CGPoint(x: r.minX + tl, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

private struct MinisStringDropDelegate: DropDelegate {
    let action: ([String], CGPoint) -> Bool
    let targeted: (Bool) -> Void
    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [UTType.text.identifier]) }
    func dropEntered(info: DropInfo) { targeted(true) }
    func dropExited(info: DropInfo) { targeted(false) }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        targeted(false)
        let providers = info.itemProviders(for: [UTType.text.identifier])
        guard !providers.isEmpty else { return false }
        let location = info.location
        let group = DispatchGroup()
        let lock = NSLock()
        var values: [Int: String] = [:]
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                defer { group.leave() }
                if let string = object as? String {
                    lock.lock(); values[index] = string; lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            let items = values.keys.sorted().compactMap { values[$0] }
            if !items.isEmpty { _ = action(items, location) }
        }
        return true
    }
}

extension View {
    @ViewBuilder func minisDraggable(_ value: String) -> some View {
        if #available(iOS 16.0, *) { draggable(value) }
        else { onDrag { NSItemProvider(object: value as NSString) } }
    }
    @ViewBuilder func minisDropDestination(for type: String.Type,
        action: @escaping ([String], CGPoint) -> Bool,
        isTargeted: @escaping (Bool) -> Void) -> some View {
        if #available(iOS 16.0, *) {
            dropDestination(for: String.self, action: action, isTargeted: isTargeted)
        } else {
            onDrop(of: [UTType.text.identifier], delegate: MinisStringDropDelegate(action: action, targeted: isTargeted))
        }
    }
    @ViewBuilder func minisHidePersistentSystemOverlays() -> some View {
        if #available(iOS 16.0, *) { persistentSystemOverlays(.hidden) }
        else { self } // Legacy full-screen hosting controllers own the home indicator.
    }
}
