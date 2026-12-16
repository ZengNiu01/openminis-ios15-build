import SwiftUI
import WidgetKit

@main
struct AgentWidgetBundle: WidgetBundle {
    var body: some Widget {
        availableWidgets()
    }

    // Explicit returns disable result-builder inference here. Swift permits
    // distinct opaque return types across a runtime availability boundary.
    private func availableWidgets() -> some Widget {
        if #available(iOSApplicationExtension 16.1, *) {
            return WidgetBundleBuilder.buildBlock(AgentLiveActivityWidget())
        } else {
            return WidgetBundleBuilder.buildBlock(MinisLegacyLaunchWidget())
        }
    }
}

private struct MinisLegacyLaunchEntry: TimelineEntry {
    let date: Date
}
private struct MinisLegacyLaunchProvider: TimelineProvider {
    func placeholder(in context: Context) -> MinisLegacyLaunchEntry { .init(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (MinisLegacyLaunchEntry) -> Void) { completion(.init(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<MinisLegacyLaunchEntry>) -> Void) {
        completion(Timeline(entries: [.init(date: Date())], policy: .never))
    }
}
private struct MinisLegacyLaunchWidget: Widget {
    let kind = "com.zengniu.minis.app.legacy-launch"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MinisLegacyLaunchProvider()) { _ in
            VStack(spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.title)
                Text("Minis").font(.headline)
                Text("打开聊天与项目").font(.caption)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .widgetURL(URL(string: "zengniu-minis://new_chat"))
        }
        .configurationDisplayName("Minis")
        .description("打开 Minis 聊天与原生开发项目。")
        .supportedFamilies([.systemSmall])
    }
}
