// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// [T-attention-banner-style] 任务提示的五种呈现方式，用户在外观设置里自选。
///
/// 默认沿用原来的大卡片；其余四种是针对「太占地方、挡住内容」的替代形态：
/// 单行胶囊、顶部细线、紧凑卡片、角落球。它们共用同一个挂载点
/// （`SessionAttentionBanners`），只改变形态与落点。
enum AttentionBannerStyle: String, CaseIterable, Identifiable {
    case card
    case capsule
    case thread
    case compact
    case cornerHub

    static let key = "attentionBanner.style"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .card: return "默认"
        case .capsule: return "单行胶囊"
        case .thread: return "顶部细线"
        case .compact: return "紧凑卡片"
        case .cornerHub: return "角落圆球"
        }
    }

    var detail: String {
        switch self {
        case .card:
            return "原来的大卡片：图标、标题、会话与多行消息，置于顶部。信息最全，占位也最多。"
        case .capsule:
            return "一条 34pt 胶囊，多个任务合并为「N 个任务」，贴在输入框上方，不压消息。"
        case .thread:
            return "屏幕顶部 3pt 彩色细线，颜色代表任务类型，点一下才展开详情。几乎不占空间。"
        case .compact:
            return "45pt 紧凑卡片，标题与消息各一行，最多显示两条，其余折叠。"
        case .cornerHub:
            return "右下角 42pt 圆球显示任务数量，点开查看列表。内容区完全没有遮挡。"
        }
    }

    /// 落点：顶部 / 底部（输入框上方）/ 右下角。
    var placement: Placement {
        switch self {
        case .card, .thread: return .top
        case .capsule, .compact: return .bottom
        case .cornerHub: return .trailingBottom
        }
    }

    enum Placement { case top, bottom, trailingBottom }
}

// MARK: - 单行胶囊（组合 1）

/// 多个任务合并成一条：主标题 + 摘要 + 进度 + 「+N」。
struct AttentionCapsuleBar: View {
    let events: [SessionAttentionCenter.Event]
    let onOpen: (SessionAttentionCenter.Event) -> Void
    let onDismiss: (String) -> Void

    private var primary: SessionAttentionCenter.Event? { events.first }
    private var family: SessionAttentionCenter.Event.Family { primary?.family ?? .info }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: family.icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(family.tint)
                .frame(width: 19, height: 19)
                .background(family.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            Text(family.title)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(family.tint)
                .fixedSize()

            Text(summary)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if events.count > 1 {
                Text("+\(events.count - 1)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.primary.opacity(0.10), in: Capsule())
            }

            Button {
                for event in events { onDismiss(event.id) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 11)
        .frame(height: 34)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(
                family.isWarning ? Color.red.opacity(0.7) : Color.primary.opacity(0.10),
                lineWidth: family.isWarning ? 1.2 : 0.5)
        }
        .contentShape(Capsule())
        .onTapGesture { if let primary { onOpen(primary) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(family.title)：\(summary)")
    }

    private var summary: String {
        guard let primary else { return "" }
        if events.count > 1 {
            // 合并展示时优先说「在做什么」，不让一串标题把一行撑爆。
            return events.prefix(2).map { $0.message.isEmpty ? $0.title : $0.message }
                .joined(separator: " · ")
        }
        return primary.message.isEmpty ? primary.title : primary.message
    }
}

// MARK: - 顶部细线（组合 2）

/// 3pt 彩色线 + 点击展开一格。颜色取最高优先级任务的 family。
struct AttentionThreadLine: View {
    let events: [SessionAttentionCenter.Event]
    let onOpen: (SessionAttentionCenter.Event) -> Void

    @State private var expanded = false

    private var family: SessionAttentionCenter.Event.Family {
        // 警告优先：红 > 橙 > 其他，保证出问题时那 3pt 是红的。
        events.first { $0.family == .error }?.family
            ?? events.first { $0.family == .network }?.family
            ?? events.first?.family
            ?? .info
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                family.tint.opacity(0.28)
                family.tint.opacity(0.95)
                    .frame(width: progressWidth)
            }
            .frame(height: 3)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { expanded.toggle() } }

            if expanded, let first = events.first {
                AttentionCompactCard(
                    event: first,
                    extraCount: events.count - 1,
                    onOpen: onOpen,
                    onDismiss: nil
                )
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .background(alignment: .top) { Color.clear }
        .accessibilityLabel("\(family.title)，\(events.count) 个任务，点按查看")
        .accessibilityAddTraits(.isButton)
    }

    /// 有明确进度就画出来，否则给一段固定宽度让它看起来"在跑"。
    private var progressWidth: CGFloat {
        guard let text = events.first?.message else { return 90 }
        let digits = text.split(separator: "/").compactMap { Int($0.filter(\.isNumber)) }
        if digits.count == 2, digits[1] > 0 {
            return CGFloat(min(1, Double(digits[0]) / Double(digits[1]))) * 390
        }
        return 90
    }
}

// MARK: - 紧凑卡片（组合 3）

/// 45pt：图标 + 一行标题 + 一行消息。标题与消息各自截断，不换行。
struct AttentionCompactCard: View {
    let event: SessionAttentionCenter.Event
    var extraCount: Int = 0
    let onOpen: (SessionAttentionCenter.Event) -> Void
    let onDismiss: ((String) -> Void)?

    private var family: SessionAttentionCenter.Event.Family { event.family }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: family.icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(family.tint)
                .frame(width: 24, height: 24)
                .background(family.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Button { onOpen(event) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(event.title.isEmpty ? family.title : event.title)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                        if extraCount > 0 {
                            Text("+\(extraCount)")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(event.message)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if let onDismiss {
                Button { onDismiss(event.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(family.isWarning ? Color.red.opacity(0.65) : Color.primary.opacity(0.10),
                              lineWidth: family.isWarning ? 1.1 : 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(family.title)：\(event.title)，\(event.message)")
    }
}

// MARK: - 角落圆球（组合 4）

/// 右下角 42pt 圆球，数字是任务数；点开弹出一列紧凑卡片。
struct AttentionCornerHub: View {
    let events: [SessionAttentionCenter.Event]
    let onOpen: (SessionAttentionCenter.Event) -> Void
    let onDismiss: (String) -> Void

    @State private var showingList = false

    private var family: SessionAttentionCenter.Event.Family {
        events.first { $0.family == .error }?.family
            ?? events.first { $0.family == .network }?.family
            ?? events.first?.family
            ?? .info
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if showingList {
                VStack(spacing: 5) {
                    ForEach(events) { event in
                        AttentionCompactCard(
                            event: event,
                            onOpen: { onOpen($0); showingList = false },
                            onDismiss: { onDismiss($0) }
                        )
                    }
                }
                .frame(maxWidth: 320)
                .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
            }

            Button {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) { showingList.toggle() }
            } label: {
                ZStack {
                    Circle().fill(.ultraThinMaterial)
                    Circle().strokeBorder(
                        family.isWarning ? Color.red.opacity(0.75) : Color.primary.opacity(0.14),
                        lineWidth: family.isWarning ? 1.6 : 0.6)
                    VStack(spacing: 0) {
                        Text("\(events.count)")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(family.tint)
                        Text("任务")
                            .font(.system(size: 7, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 42, height: 42)
                .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(events.count) 个任务进行中，点按查看")
        }
    }
}