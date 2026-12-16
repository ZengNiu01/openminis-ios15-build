import SwiftUI

/// Store no iOS16 metadata in the iOS15 path. Modern stacks rebuild a native
/// NavigationPath from each value's underlying Hashable type, never AnyHashable.
struct MinisNavigationPath: Equatable {
    var values: [AnyHashable] = []
    init() { }
    init<S: Sequence>(_ values: S) where S.Element: Hashable { self.values = values.map(AnyHashable.init) }
    var count: Int { values.count }
    var isEmpty: Bool { values.isEmpty }
    mutating func append<T: Hashable>(_ value: T) { values.append(AnyHashable(value)) }
    mutating func removeLast(_ count: Int = 1) { values.removeLast(Swift.max(0, Swift.min(count, values.count))) }
    var codable: [String]? {
        var result: [String] = []
        for value in values.reversed() {
            guard let value = value.base as? String, let data = try? JSONEncoder().encode(value) else { return nil }
            result += ["Swift.String", String(decoding: data, as: UTF8.self)]
        }
        return result
    }
}

private final class MinisNavigationRouter: ObservableObject {
    var path: Binding<MinisNavigationPath>
    var destinations: [ObjectIdentifier: (AnyHashable) -> AnyView?] = [:]
    init(path: Binding<MinisNavigationPath>) { self.path = path }
    func destination(for value: AnyHashable) -> AnyView {
        for resolve in destinations.values { if let view = resolve(value) { return view } }
        return AnyView(Text("此页面暂时无法打开，请返回后重试。"))
    }
}
private struct MinisNavigationRouterKey: EnvironmentKey { static let defaultValue: MinisNavigationRouter? = nil }
private extension EnvironmentValues {
    var minisNavigationRouter: MinisNavigationRouter? {
        get { self[MinisNavigationRouterKey.self] }
        set { self[MinisNavigationRouterKey.self] = newValue }
    }
}

private struct MinisModernPathKey: EnvironmentKey { static let defaultValue: Binding<MinisNavigationPath>? = nil }
private extension EnvironmentValues {
    var minisModernPath: Binding<MinisNavigationPath>? {
        get { self[MinisModernPathKey.self] }
        set { self[MinisModernPathKey.self] = newValue }
    }
}

struct MinisNavigationStack<Content: View>: View {
    @State private var localPath = MinisNavigationPath()
    private let externalPath: Binding<MinisNavigationPath>?
    private let content: Content
    init(@ViewBuilder content: () -> Content) { externalPath = nil; self.content = content() }
    init(path: Binding<MinisNavigationPath>, @ViewBuilder content: () -> Content) { externalPath = path; self.content = content() }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            if let externalPath {
                MinisModernNavigationHost(path: externalPath, content: content)
            } else {
                // Static links and nested sheets need no custom router or path.
                // Reset inherited legacy routing at each independent stack.
                SwiftUI.NavigationStack {
                    content.environment(\.minisNavigationRouter, nil).environment(\.minisModernPath, nil)
                }
            }
        } else {
            MinisLegacyNavigationHost(path: externalPath ?? $localPath, content: content)
        }
    }
}

@available(iOS 16.0, *)
private struct MinisModernNavigationHost<Content: View>: View {
    @Binding var path: MinisNavigationPath
    let content: Content
    private var nativePath: Binding<SwiftUI.NavigationPath> {
        Binding(get: {
            var native = SwiftUI.NavigationPath()
            for value in path.values {
                // Opening the existential preserves String / SettingsDestination
                // metadata for SwiftUI's native typed destination registration.
                if let typed = value.base as? any Hashable { native.append(typed) }
            }
            return native
        }, set: { updated in
            // Native back gestures only remove values. Programmatic pushes use
            // MinisNavigationPath; MinisValueNavigationLink has a native branch.
            if updated.count < path.count { path.removeLast(path.count - updated.count) }
        })
    }
    var body: some View {
        SwiftUI.NavigationStack(path: nativePath) {
            content.environment(\.minisNavigationRouter, nil).environment(\.minisModernPath, $path)
        }
    }
}

/// Only iOS15 uses the custom route table and recursive hidden push links.
private struct MinisLegacyNavigationHost<Content: View>: View {
    @Binding var path: MinisNavigationPath
    let content: Content
    @StateObject private var router: MinisNavigationRouter
    init(path: Binding<MinisNavigationPath>, content: Content) {
        _path = path; self.content = content
        _router = StateObject(wrappedValue: MinisNavigationRouter(path: path))
    }
    var body: some View {
        let _ = updateRouterBinding()
        NavigationView {
            content.background(MinisNavigationPush(depth: 0))
                .environment(\.minisNavigationRouter, router)
        }.navigationViewStyle(.stack)
    }
    private func updateRouterBinding() { router.path = $path }
}

private struct MinisNavigationPush: View {
    let depth: Int
    @Environment(\.minisNavigationRouter) private var router
    var body: some View {
        if let router {
            NavigationLink(isActive: Binding(get: { router.path.wrappedValue.count > depth }, set: { active in
                if !active, router.path.wrappedValue.count > depth {
                    router.path.wrappedValue.removeLast(router.path.wrappedValue.count - depth)
                }
            })) {
                if router.path.wrappedValue.values.indices.contains(depth) {
                    router.destination(for: router.path.wrappedValue.values[depth])
                        .background(AnyView(MinisNavigationPush(depth: depth + 1)))
                        .environment(\.minisNavigationRouter, router)
                }
            } label: { EmptyView() }
            .hidden()
        }
    }
}

private struct MinisDestinationModifier<Value: Hashable, Destination: View>: ViewModifier {
    let type: Value.Type
    let destination: (Value) -> Destination
    @Environment(\.minisNavigationRouter) private var router
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            // Native registration has the same lifetime/environment as the
            // destination builder. No synchronous mutation of a route table.
            content.navigationDestination(for: type, destination: destination)
        } else {
            registered(content)
        }
    }
    private func registered(_ content: Content) -> Content {
        router?.destinations[ObjectIdentifier(type)] = { value in
            guard let typed = value.base as? Value else { return nil }
            return AnyView(destination(typed))
        }
        return content
    }
}
extension View {
    func minisNavigationDestination<Value: Hashable, Destination: View>(for type: Value.Type, @ViewBuilder destination: @escaping (Value) -> Destination) -> some View {
        modifier(MinisDestinationModifier(type: type, destination: destination))
    }
}

struct MinisValueNavigationLink<Value: Hashable, Label: View>: View {
    let value: Value
    let label: Label
    @Environment(\.minisNavigationRouter) private var router
    @Environment(\.minisModernPath) private var modernPath
    init(value: Value, @ViewBuilder label: () -> Label) { self.value = value; self.label = label() }
    @ViewBuilder var body: some View {
        if #available(iOS 16.0, *) {
            if let modernPath {
                Button { modernPath.wrappedValue.append(value) } label: { label }.buttonStyle(.plain)
            } else {
                NavigationLink(value: value) { label }
            }
        } else {
            Button { router?.path.wrappedValue.append(value) } label: { label }.buttonStyle(.plain)
        }
    }
}
