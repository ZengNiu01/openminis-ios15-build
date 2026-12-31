// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

struct SpendKey: Hashable, Sendable {
    let provider: String
    let model: String
}

struct SpendTokens: Sendable, Codable {
    var input = 0, output = 0, read = 0, write = 0, count = 0
    var total: Int { input + output + read + write }
    var hit: Double { Double(read) / Double(max(1, input + read + write)) }
    mutating func add(_ x: Self) {
        input += x.input; output += x.output; read += x.read; write += x.write; count += x.count
    }
}

struct SpendEvent: Sendable {
    let id: String, at: Date, key: SpendKey, name: String, usage: SpendTokens
    init?(id: String, at: Date, provider: String?, model: String?, label: String?, kind: String?, usage: StoredTokenUsage) {
        let t = SpendTokens(input: usage.inputTokens, output: usage.outputTokens,
                            read: usage.cacheReadTokens, write: usage.cacheCreationTokens, count: 1)
        guard [t.input, t.output, t.read, t.write].allSatisfy({ (0...100_000_000_000).contains($0) }),
              t.total > 0, at.timeIntervalSince1970.isFinite, at.timeIntervalSince1970 > 0 else { return nil }
        let p = provider ?? "", m = model ?? ""
        self.id = id; self.at = at; self.usage = t
        self.key = SpendKey(provider: p.isEmpty ? "legacy:" + (kind ?? "") : p, model: m)
        self.name = label?.isEmpty == false ? (label ?? m) : (m.isEmpty ? "未记录模型" : m)
    }
}

// One balance per account, not one per binding. No credentials or chat content.
struct SpendPoint: Codable, Sendable {
    let pool: String, members: [String], currency: String, at: Date, amount: Decimal
    let cap: Decimal?, used: Decimal?, expiry: Date?
}

struct SpendMoney: Sendable {
    var allocated: Decimal = 0
    var inferred: Decimal = 0
    var other: Decimal = 0
    var sum: Decimal { allocated + inferred + other }
    mutating func add(_ x: Self) { allocated += x.allocated; inferred += x.inferred; other += x.other }
}

struct SpendValue: Sendable {
    var tokens = SpendTokens()
    var money: [String: SpendMoney] = [:]
    var missing = 0
    var badge: String {
        if money.isEmpty { return missing > 0 ? "待估算" : "暂无用量" }
        let fromBalance = money.values.contains { $0.allocated > 0 }
        let estimated = money.values.contains { $0.inferred > 0 }
        if money.values.contains(where: { $0.other > 0 }) {
            let label = (estimated || fromBalance) ? "含其他预计用量金额" : "其他预计用量金额"
            return missing > 0 ? label + " · 部分" : label
        }
        let text = estimated ? (fromBalance ? "分摊 + 估算" : "同模型估算") : "余额分摊"
        return missing > 0 ? text + " · 部分" : text
    }
    mutating func add(_ x: Self) {
        tokens.add(x.tokens); missing += x.missing
        for (code, m) in x.money { money[code, default: SpendMoney()].add(m) }
    }
    static func sum<S: Sequence>(_ rows: S) -> Self where S.Element == Self {
        rows.reduce(into: Self()) { $0.add($1) }
    }
}

struct SpendLine: Sendable, Identifiable {
    var id: SpendKey
    var name: String
    var value = SpendValue()
    var since = SpendValue()
    var sources = Set<String>()
}

struct SpendDay: Sendable, Identifiable {
    let id: Date
    var lines: [SpendKey: SpendLine] = [:]
    var balances: [String: SpendPoint] = [:]
    var adjustments = 0
    var value: SpendValue { SpendValue.sum(lines.values.map(\.value)) }
    func scoped(to provider: String?) -> SpendDay {
        guard let provider else { return self }
        var d = self
        d.lines = lines.filter { $0.key.provider == provider }
        return d
    }
}

struct SpendReport: Sendable {
    let days: [SpendDay] // newest first; 30 calendar days including empty ones
    let history: [SpendKey: SpendLine]
    let reset: Date?
    let all: SpendValue
    let recent: SpendValue
    let skipped: Int
    let updated: Date
    let canUndo: Bool
    let orderedModels: [String: [SpendKey]]
    let writeWarning: Bool
}

// Prices are derived independently inside each local calendar day. A debit is
// not a vendor invoice: don't promote it to one, or reuse an estimate as a rate.
enum SpendPricing {
    // Used only to decide whether a balance/same-model price is pending.
    // No price can be supplied by the configured catalog.
    struct Catalog: Equatable, Sendable {
        var providers = Set<String>()
        var models = Set<String>()
    }

    struct Record {
        let at: Date, key: SpendKey, name: String; var tokens: SpendTokens
    }
    private struct Reference {
        var cost: Decimal = 0
        var tokens = 0
        var providers = Set<String>()
    }
    private struct Assigned {
        var currency: String, amount: Decimal
    }
    private static func debit(_ a: SpendPoint, _ b: SpendPoint) -> Decimal? {
        guard a.pool == b.pool, a.currency == b.currency, a.at < b.at,
              a.members == b.members, a.cap == b.cap, b.amount < a.amount,
              a.expiry.map({ $0 > b.at }) ?? true else { return nil }
        let delta = a.amount - b.amount
        if let before = a.used, let after = b.used, after - before != delta { return nil }
        return delta
    }

    static func price(_ date: Date, _ rows: [Record], _ points: [SpendPoint], reset: Date?,
                      catalog: Catalog = Catalog()) -> SpendDay {
        var result = SpendDay(id: date)
        var assigned: [Int: Assigned] = [:]
        var refs: [String: [String: Reference]] = [:]
        var accounts: [String: Set<String>] = [:]
        for point in points {
            for id in point.members {
                accounts[id, default: []].insert(point.pool)
                result.balances[id] = point
            }
        }
        let index = Dictionary(grouping: rows.indices, by: { rows[$0].key.provider })
        // Inputs are chronological; each index belongs to at most one (a,b].
        for list in Dictionary(grouping: points, by: { $0.pool }).values {
            var offsets: [String: Int] = [:]
            for (a, b) in zip(list, list.dropFirst()) {
                guard b.amount != a.amount else { continue }
                guard let delta = debit(a, b), b.members.allSatisfy({ accounts[$0]?.count == 1 }) else {
                    result.adjustments += 1; continue
                }
                var slice: [Int] = []
                var weight = 0
                for p in b.members {
                    guard let indices = index[p] else { continue }
                    var pos = offsets[p] ?? 0
                    while pos < indices.count, rows[indices[pos]].at <= b.at {
                        let i = indices[pos]; pos += 1
                        if rows[i].at > a.at { weight += rows[i].tokens.total; slice.append(i) }
                    }
                    offsets[p] = pos
                }
                guard weight > 0 else { result.adjustments += 1; continue }
                var remainder = delta
                let singleModel = Set(slice.map { rows[$0].key.model }).count == 1
                for i in slice {
                    let r = rows[i]
                    let part = i == slice.last ? remainder : delta * Decimal(r.tokens.total) / Decimal(weight)
                    remainder -= part
                    assigned[i] = Assigned(currency: b.currency, amount: part)
                    // Mixed-model allocations do not establish a reliable peer rate.
                    guard singleModel, !r.key.model.isEmpty else { continue }
                    var ref = refs[r.key.model]?[b.currency] ?? Reference()
                    ref.tokens += r.tokens.total; ref.cost += part; ref.providers.formUnion(b.members)
                    refs[r.key.model, default: [:]][b.currency] = ref
                }
            }
        }
        // Compute once from today's settled, single-model debit intervals.
        // Inferred amounts never enter refs. Aggregating totals (not rates)
        // weights each sample by its actual token volume.
        var comparable = catalog.models
        for row in rows where accounts[row.key.provider] != nil || catalog.providers.contains(row.key.provider) {
            comparable.insert(row.key.model)
        }
        var pooled: [String: Reference] = [:]
        for model in refs.keys.sorted() {
            guard let rates = refs[model] else { continue }
            for (code, sample) in rates where !code.isEmpty && sample.tokens > 0 && sample.cost > 0 {
                pooled[code, default: Reference()].tokens += sample.tokens
                pooled[code, default: Reference()].cost += sample.cost
            }
        }
        for (i, r) in rows.enumerated() {
            var line = result.lines[r.key] ?? SpendLine(id: r.key, name: r.name)
            var value = SpendValue(tokens: r.tokens)
            if let x = assigned[i] {
                value.money[x.currency] = SpendMoney(allocated: x.amount)
            } else if !r.key.provider.hasPrefix("legacy:"), accounts[r.key.provider] == nil,
                      !catalog.providers.contains(r.key.provider),
                      let rates = refs[r.key.model], rates.count == 1, let (code, ref) = rates.first,
                      !ref.providers.contains(r.key.provider), ref.tokens > 0 {
                let price = ref.cost * Decimal(r.tokens.total) / Decimal(ref.tokens)
                value.money[code] = SpendMoney(inferred: price)
                line.sources.formUnion(ref.providers)
            } else if !r.key.model.isEmpty, !r.key.provider.isEmpty, !r.key.provider.hasPrefix("legacy:"),
                      accounts[r.key.provider] == nil, !catalog.providers.contains(r.key.provider),
                      !comparable.contains(r.key.model), refs[r.key.model] == nil,
                      pooled.count == 1, let (code, sample) = pooled.first, sample.tokens > 0 {
                let price = sample.cost * Decimal(r.tokens.total) / Decimal(sample.tokens)
                value.money[code] = SpendMoney(other: price)
            } else { value.missing = r.tokens.count }
            line.value.add(value)
            if reset == nil || r.at >= (reset ?? .distantPast) { line.since.add(value) }
            result.lines[r.key] = line
        }
        return result
    }
}
