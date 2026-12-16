// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The SDK18 geometry API is back-deployed to iOS16, but SDK17.2 has no
/// declaration for it. Preserve measurements instead of deleting callbacks.
private struct MinisGeometryPreference<Value: Equatable>: PreferenceKey {
    static var defaultValue: Value? { nil }
    static func reduce(value: inout Value?, nextValue: () -> Value?) {
        if let next = nextValue() { value = next }
    }
}

private struct MinisLegacyGeometryObserver<Value: Equatable>: ViewModifier {
    let transform: (GeometryProxy) -> Value
    let action: (Value) -> Void
    @State private var lastObserved: Value?
    @State private var deliveryToken: UUID?

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                Color.clear.preference(key: MinisGeometryPreference<Value>.self,
                                       value: Optional(transform(proxy)))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onPreferenceChange(MinisGeometryPreference<Value>.self) { value in
            guard let value, lastObserved != value else { return }
            lastObserved = value
            let token = UUID()
            deliveryToken = token
            // Never mutate the caller's layout state while evaluating the
            // GeometryReader body. Coalesce updates and cancel stale delivery
            // after disappearance. Device async-renderer regression is untested.
            Task { @MainActor in
                await Task.yield()
                guard deliveryToken == token else { return }
                action(value)
            }
        }
        .onDisappear {
            deliveryToken = nil
            lastObserved = nil
        }
    }
}

extension View {
    @ViewBuilder
    func minisOnGeometryChange<Value: Equatable>(
        for type: Value.Type,
        of transform: @escaping (GeometryProxy) -> Value,
        action: @escaping (Value) -> Void
    ) -> some View {
        #if compiler(>=6.0)
        if #available(iOS 16.0, *) {
            self.onGeometryChange(for: type, of: transform, action: action)
        } else {
            self.modifier(MinisLegacyGeometryObserver(transform: transform, action: action))
        }
        #else
        self.modifier(MinisLegacyGeometryObserver(transform: transform, action: action))
        #endif
    }
}
