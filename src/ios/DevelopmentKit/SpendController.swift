// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Combine
import CryptoKit
import UIKit

struct SpendAccount: Identifiable, Sendable {
    var id: String, name: String, point: SpendPoint?
    var available: Bool, stale: Bool = false
    var balanceModels = Set<String>()
}

extension QuotaStore {
    // Share the app's selection and freshness rules. Never convert subscription
    // windows, arbitrary points, or percentages into an amount of money.
    func spendAccount(_ id: String, name: String, enabled: Bool) -> SpendAccount {
        let empty = SpendAccount(id: id, name: name, point: nil, available: false)
        guard let sid = subjectId(for: id) else { return empty }
        let prepaid = pools(of: sid).filter { $0.kind == .prepaidBalance && !$0.unlimited }
        guard let head = QuotaHeadline.pick(prepaid, now: Date(), freshness: freshnessPolicy, thresholds: thresholds),
              case let .currency(code) = head.pool.unit, !code.isEmpty,
              let amounts = head.pool.amounts, let amount = amounts.remaining, !amount.isNaN else { return empty }
        let key = Data(SHA256.hash(data: Data(head.pool.id.rawValue.utf8))).base64EncodedString()
        let members = Array(Set([id] + sharingInstanceIds(for: id))).sorted()
        let p = SpendPoint(pool: key, members: members, currency: code.uppercased(), at: head.pool.observedAt,
                          amount: amount, cap: amounts.total, used: amounts.used,
                          expiry: amounts.breakdown.compactMap(\.expiresAt).min())
        return SpendAccount(id: id, name: name, point: head.status.freshness == .expired ? nil : p,
                            available: enabled && head.status.freshness != .expired,
                            stale: head.status.freshness != .fresh)
    }

    func spendDidFetch(_ id: String) {
        guard let point = spendAccount(id, name: "", enabled: true).point else { return }
        Task(priority: .utility) { await SpendLedger.shared.observe([point]) }
    }
}

struct SpendSnapshot: Sendable {
    let report: SpendReport
    let accounts: [SpendAccount]
    let byID: [String: SpendAccount]
    let providerTotals: [String: SpendValue]
    let tokenTotals: [SpendTokens]
    func name(_ id: String) -> String { byID[id]?.name ?? "历史账户" }

    init(report r: SpendReport, configured: [SpendAccount]) {
        report = r
        let known = Set(configured.map(\.id))
        var all = configured
        let historic = r.orderedModels.keys.filter { !known.contains($0) }.sorted()
        for id in historic {
            let kind = String(id.dropFirst(7))
            let name = id.hasPrefix("legacy:") ? "未归属 · " + (kind.isEmpty ? "历史记录" : kind) : "历史账户 · " + id.suffix(6)
            all.append(SpendAccount(id: id, name: String(name), point: nil, available: false))
        }
        var totals: [String: SpendValue] = [:]
        for (k, line) in r.days[0].lines { totals[k.provider, default: SpendValue()].add(line.value) }
        accounts = all.filter { totals[$0.id] != nil } + all.filter { totals[$0.id] == nil }
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        providerTotals = totals
        tokenTotals = [r.days[0].value.tokens, r.days[1].value.tokens, SpendValue.sum(r.history.values.map(\.value)).tokens]
    }
}

@MainActor final class SpendController: ObservableObject {
    @Published private(set) var data: SpendSnapshot?
    @Published var status = "点击余额单独刷新 · 相同账户只查一次"
    @Published var problem: String?
    @Published var busy = false
    @Published var current: String?
    private var reload: Task<Void, Never>?, action: Task<Void, Never>?
    private var observers = Set<AnyCancellable>()
    private var again = false

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [.spendDidChange, .NSCalendarDayChanged,
                                        UIApplication.willEnterForegroundNotification, UIApplication.significantTimeChangeNotification]
        Publishers.MergeMany(names.map { center.publisher(for: $0) })
            .throttle(for: .milliseconds(850), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.load() }.store(in: &observers)
        load()
    }
    func stop() {
        observers.removeAll(); action?.cancel(); reload?.cancel()
        action = nil; reload = nil; again = false; current = nil; busy = false
    }
    private func accounts() -> [SpendAccount] {
        var seen = Set<String>()
        let instances = ProviderConfigStore.shared.instances.filter { seen.insert($0.id).inserted }
        let names = Dictionary(grouping: instances, by: \.label)
        return instances.map { instance in
            var name = instance.label.isEmpty ? instance.providerType.displayName : instance.label
            if (names[instance.label]?.count ?? 0) > 1 { name += " · " + instance.id.suffix(6) }
            var account = QuotaStore.shared.spendAccount(instance.id, name: name, enabled: instance.isEnabled)
            if account.point != nil {
                let entries = ProviderConfigStore.shared.entries(for: instance.id)
                account.balanceModels = Set(entries.map { $0.model.id }.filter { !$0.isEmpty })
            }
            return account
        }
    }
    func load() {
        guard reload == nil, !busy else { again = true; return }
        reload = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.again = false
                let captured = self.accounts()
                do {
                    let snapshot = try await SpendLedger.shared.snapshot(captured)
                    guard !Task.isCancelled else { return }
                    self.data = snapshot; self.problem = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    self.problem = "本机用量暂时无法读取。已有记录仍保留。"
                }
            } while self.again && !self.busy
            self.reload = nil
        }
    }

    func refresh(id: String? = nil) {
        guard !busy else { return }
        var pools = Set<String>()
        let queue = accounts().filter { a in
            guard a.available, id == nil || a.id == id, let key = a.point?.pool else { return false }
            return pools.insert(key).inserted
        }
        guard !queue.isEmpty else { status = "没有可刷新的预付余额"; load(); return }
        busy = true
        action = Task { [weak self] in
            guard let self else { return }
            var ok = 0, blocked = 0, failed = 0, unavailable = 0
            for (i, a) in queue.enumerated() {
                guard !Task.isCancelled else { return }
                guard let instance = ProviderConfigStore.shared.instance(for: a.id), instance.isEnabled,
                      let before = self.currentPoint(a.id), before.pool == a.point?.pool else { unavailable += 1; continue }
                self.current = a.id; self.status = "正在刷新 \(a.name) · \(i + 1)/\(queue.count)"
                let result = await QuotaStore.shared.refresh(instanceId: a.id, forced: true, reason: "spendSummaryManual")
                guard !Task.isCancelled else { return }
                switch result {
                case .refreshed:
                    if let next = self.currentPoint(a.id), next.at > before.at { ok += 1 } else { unavailable += 1 }
                case .blocked: blocked += 1
                case .failed, .capabilityFailed: failed += 1
                default: unavailable += 1
                }
            }
            self.status = "已刷新 \(ok)" + (failed > 0 ? " · 失败 \(failed)" : "")
                + (blocked > 0 ? " · 限流 \(blocked)" : "") + (unavailable > 0 ? " · 无新余额 \(unavailable)" : "")
            self.current = nil; self.busy = false; self.action = nil; self.load()
        }
    }
    private func currentPoint(_ id: String) -> SpendPoint? {
        QuotaStore.shared.spendAccount(id, name: "", enabled: true).point
    }
    func reset(undo: Bool) {
        guard !busy else { return }
        busy = true
        let cut = Date()
        action = Task { [weak self] in
            guard let self else { return }
            do {
                try await SpendLedger.shared.setCounter(since: undo ? nil : cut)
                guard !Task.isCancelled else { return }
                self.status = undo ? "已恢复上次累计起点" : "已从现在开始重新累计"
            } catch { self.status = "未能变更累计起点，请重试" }
            guard !Task.isCancelled else { return }
            self.busy = false; self.action = nil; self.load()
        }
    }
}

extension SpendLedger {
    func snapshot(_ accounts: [SpendAccount]) throws -> SpendSnapshot {
        let samples = accounts.compactMap(\.point)
        var catalog = SpendPricing.Catalog()
        for account in accounts {
            guard let sample = account.point else { continue }
            catalog.providers.formUnion(sample.members)
            catalog.models.formUnion(account.balanceModels)
        }
        let r = try report(samples: samples, catalog: catalog)
        return SpendSnapshot(report: r, configured: accounts)
    }
}
