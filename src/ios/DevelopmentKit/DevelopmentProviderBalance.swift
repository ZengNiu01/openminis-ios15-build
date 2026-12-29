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

    @State private var request: UUID?
    @State private var manualTask: Task<Void, Never>?

    var body: some View {
        let value = presentation
        Button(action: refreshNow) {
            Text(verbatim: value.text)
                .font(.system(size: 9))
                .foregroundStyle(value.tone.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: true)
                .opacity(request != nil ? 0.55 : 1)
                .contentShape(Rectangle().inset(by: -3))
        }
        .buttonStyle(.plain)
        .disabled(instanceId == nil || request != nil || scenePhase != .active)
        .accessibilityLabel(Text(verbatim: "刷新提供商余额"))
        .accessibilityValue(Text(verbatim: value.text))
        .onChange(of: refreshTaskKey) { _ in cancelFeedback() }
        .onDisappear { cancelFeedback() }
        .task(id: refreshTaskKey) {
            guard scenePhase == .active, let id = instanceId else { return }
            while !Task.isCancelled, scenePhase == .active {
                let result = await quota.refresh(instanceId: id, forced: false,
                    reason: "chatNavBarBalanceMinute", automaticInterval: 60)
                // On re-entry (or a manual refresh) sleep only until the next
                // eligible minute, rather than skipping a tick for a fresh cache.
                var delay: TimeInterval = 60
                if case .blocked(.tooSoon(let until)) = result {
                    delay = min(60, max(1, until.timeIntervalSinceNow + 0.05))
                }
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                catch { return }
            }
        }
    }

    private func cancelFeedback() {
        manualTask?.cancel()
        manualTask = nil
        request = nil
    }

    private func refreshNow() {
        guard let id = instanceId, request == nil, scenePhase == .active else { return }
        let token = UUID()
        request = token
        manualTask = Task { @MainActor in
            let result = await quota.refresh(instanceId: id, forced: true, reason: "chatNavBarBalanceTap")
            guard !Task.isCancelled, request == token else { return }
            request = nil
            manualTask = nil
            switch result {
            case .refreshed:
                MinisToast.show(quota.visibleBalance(id) == nil ? "余额不可用" : "余额已刷新")
            case .blocked(.forcedDebounce), .blocked(.serverCooldown):
                MinisToast.show("刷新受限，请稍后再试")
            case .failed, .blocked: MinisToast.show("余额刷新失败，请稍后再试")
            default: MinisToast.show("余额不可用")
            }
        }
    }

    private var presentation: (text: String, tone: QuotaTone) {
        guard let instanceId, let value = quota.visibleBalance(instanceId) else {
            return ("余额不可用", .normal)
        }
        return value
    }
}

extension QuotaStore {
    /// Prepaid funds only. A window, percentage, or cap isn't an account balance.
    func visibleBalance(_ id: String) -> (text: String, tone: QuotaTone)? {
        guard let subject = subjectId(for: id) else { return nil }
        let balances = pools(of: subject).filter { $0.kind == .prepaidBalance }
        guard let head = QuotaHeadline.pick(balances, now: Date(), freshness: freshnessPolicy, thresholds: thresholds),
              head.status.freshness != .expired, let amount = head.pool.amounts?.remaining else { return nil }
        return ("余额 " + QuotaFormat.amount(amount, unit: head.pool.unit), QuotaToneRules.tone(head.status))
    }
}
