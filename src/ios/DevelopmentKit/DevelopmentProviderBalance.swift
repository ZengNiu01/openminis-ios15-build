// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A live child of the equatable toolbar: quota changes redraw this view without
/// invalidating the chat title on each streamed token. No credential reads here.
@MainActor struct DevelopmentProviderBalance: View {
    let instanceId: String?
    @ObservedObject private var quota = QuotaStore.shared
    @Environment(\.scenePhase) private var scenePhase

    private var refreshTaskKey: String {
        (instanceId ?? "") + (scenePhase == .active ? ":active" : ":inactive")
    }

    var body: some View {
        let value = presentation
        Text(verbatim: value.text)
            .font(.system(size: 9))
            .foregroundStyle(value.tone.color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .accessibilityLabel(Text(verbatim: "提供商余额"))
            .accessibilityValue(Text(verbatim: value.text))
            .quotaWatch(instanceId: instanceId, reason: "chatNavBarBalance")
            .task(id: refreshTaskKey) {
                guard scenePhase == .active, let id = instanceId else { return }
                while !Task.isCancelled {
                    _ = await quota.refresh(instanceId: id, forced: false,
                                            reason: "chatNavBarBalanceMinute", automaticInterval: 60)
                    do { try await Task.sleep(nanoseconds: 60_000_000_000) }
                    catch { return }
                    guard scenePhase == .active, !Task.isCancelled else { return }
                }
            }
    }
    private var presentation: (text: String, tone: QuotaTone) {
        guard let instanceId, let subject = quota.subjectId(for: instanceId) else { return ("余额不可用", .normal) }
        // A spend cap or rolling-window percent is not an account balance.
        // Keep currencies/credits in their original units; never add pools up.
        let balances = quota.pools(of: subject).filter { $0.kind == .prepaidBalance }
        guard let headline = QuotaHeadline.pick(balances, now: Date(), freshness: quota.freshnessPolicy, thresholds: quota.thresholds),
              headline.status.freshness != .expired,
              let amount = headline.pool.amounts?.remaining else { return ("余额不可用", .normal) }
        return ("余额 " + QuotaFormat.amount(amount, unit: headline.pool.unit), QuotaToneRules.tone(headline.status))
    }
}
