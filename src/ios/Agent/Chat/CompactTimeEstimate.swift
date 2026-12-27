// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// [T-compact-eta] 一次成功压缩的样本：压了多少条历史、用了多久。
struct CompactTimeSample: Codable, Equatable {
    let count: Int
    let seconds: Double
    // V1 tokens measured raw history. V2 keys are separate: tokens now
    // measure the actual capped, merged request, including its instructions.
    var tokens: Int? = nil
    var firstTextSeconds: Double? = nil
    var characters: Int? = nil
}

/// Durations describe successful requests only, never failed attempts.
enum CompactTimeEstimate {
    /// 只留最近几条：压缩速度会随会话增长、模型切换而变，太老的样本反而拖偏。
    static let maxSamples = 3
    /// [T-compact-eta-cap] 最近一次样本按条数比例换算的结果是上界：
    /// 拟合值最多取它的 1.2 倍。样本里条数一多，最小二乘外推很容易把
    /// 固定开销 a 也一起放大，出现「压 90 条倒计时 6 分钟、实际 1 分多钟」。
    static let recentCapFactor = 1.2
    /// 任何估计的下限，避免"预计剩余 0:00"这种没有信息量的显示。
    static let minimumSeconds: Double = 5

    static func samplesKey(scope: String) -> String { "compact.samples.\(scope)" }
    // entry.id is provider instance + model. Never borrow timing from
    // another backend, even if the user changes models within one session.
    static func keys(scope: String, model: String) -> [String] {
        ["compact.request.v2.session.\(scope).\(model)", "compact.request.v2.model.\(model)"]
    }

    static func record(_ sample: CompactTimeSample, scope: String, model: String) {
        guard sample.count > 0, sample.seconds.isFinite, sample.seconds > 0,
              (sample.tokens ?? 0) > 0, (sample.characters ?? 0) > 0 else { return }
        for key in keys(scope: scope, model: model) {
            var list = load(key: key)
            list.append(sample)
            save(Array(list.suffix(maxSamples)), key: key)
        }
    }

    static func load(key: String) -> [CompactTimeSample] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([CompactTimeSample].self, from: data)
        else { return [] }
        return list
    }

    private static func save(_ list: [CompactTimeSample], key: String) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    // MARK: - 估计

    struct Forecast {
        let wait: Double
        let generation: Double
        let characters: Double?
        var duration: Double { wait + generation }
    }

    static func forecast(samples: [CompactTimeSample], tokens: Int) -> Forecast? {
        guard tokens > 0 else { return nil }
        let valid = samples.filter {
            guard let first = $0.firstTextSeconds, let chars = $0.characters else { return false }
            return ($0.tokens ?? 0) > 0 && chars > 0 && first.isFinite && first >= 0
                && first <= $0.seconds && $0.seconds.isFinite && $0.seconds > 0 && $0.seconds <= 960
        }
        guard !valid.isEmpty else { return nil }
        // Decode time does not double when input doubles. Summaries are
        // compressed, length-limited and contain a fixed structure. Use a
        // bounded sublinear adjustment, and a median to reject slow outliers.
        func scale(_ sample: CompactTimeSample) -> Double {
            let ratio = Double(tokens) / Double(max(1, sample.tokens ?? 1))
            return min(2, max(0.5, sqrt(ratio)))
        }
        func typical(_ value: (CompactTimeSample) -> Double) -> Double {
            let values = valid.map(value)
            if values.count == 2 {
                let latest = values[1]
                return min(1.2 * latest, 0.3 * values[0] + 0.7 * latest)
            }
            return values.sorted()[values.count / 2]
        }
        let wait = typical { ($0.firstTextSeconds ?? 0) * scale($0) }
        let seconds = typical { ($0.seconds - ($0.firstTextSeconds ?? 0)) * scale($0) }
        let chars = typical { Double($0.characters ?? 0) * scale($0) }
        // A provider may deliver the entire summary in a single packet.
        return Forecast(wait: wait, generation: max(1, minimumSeconds - wait, seconds),
                        characters: seconds >= 1 ? chars : nil)
    }

    static func forecast(scope: String, model: String, count: Int, tokens: Int,
                         recent: [CompactTimeSample]) -> Forecast? {
        // A successful sibling segment knows the current network conditions.
        if let fresh = forecast(samples: Array(recent.suffix(maxSamples)), tokens: tokens) { return fresh }
        for key in keys(scope: scope, model: model) {
            if let known = forecast(samples: load(key: key), tokens: tokens) { return known }
        }
        // No equivalent input measure in V1. Only use the same session's
        // message counts for one cold start; don't mix the two token scales.
        guard let old = fit(load(key: samplesKey(scope: scope)), count: count),
              old.isFinite, old <= 900 else { return nil }
        return Forecast(wait: 0, generation: old, characters: nil)
    }

    /// 由样本按条数拟合出的估计值。纯函数，便于单测。
    static func fit(_ samples: [CompactTimeSample], count: Int) -> Double? {
        guard count > 0 else { return nil }
        return fitAmount(samples, amount: Double(count)) { Double($0.count) }
    }

    /// [T-compact-eta-tokens] 按 token 口径拟合；只使用带 token 的样本。
    static func fitTokens(_ samples: [CompactTimeSample], tokens: Int) -> Double? {
        guard tokens > 0 else { return nil }
        let withTokens = samples.filter { ($0.tokens ?? 0) > 0 }
        guard !withTokens.isEmpty else { return nil }
        return fitAmount(withTokens, amount: Double(tokens)) { Double($0.tokens ?? 0) }
    }

    /// 拟合的公共部分：`x` 是样本的量（条数或 token），`amount` 是本次的量。
    private static func fitAmount(_ samples: [CompactTimeSample],
                                  amount n: Double,
                                  x: (CompactTimeSample) -> Double) -> Double? {
        let valid = samples.filter { x($0) > 0 && $0.seconds.isFinite && $0.seconds > 0 }
        guard !valid.isEmpty, n > 0 else { return nil }

        let raw: Double
        if valid.count == 1 {
            raw = valid[0].seconds * n / x(valid[0])
        } else {
            let xs = valid.map(x)
            let ys = valid.map { $0.seconds }
            let meanX = xs.reduce(0, +) / Double(xs.count)
            let meanY = ys.reduce(0, +) / Double(ys.count)
            var covariance = 0.0
            var variance = 0.0
            for (x, y) in zip(xs, ys) {
                covariance += (x - meanX) * (y - meanY)
                variance += (x - meanX) * (x - meanX)
            }
            if variance > 0, covariance / variance > 0 {
                let slope = covariance / variance
                // 固定开销不可能为负；夹到 0 就是"纯按条数摊"。
                let intercept = max(0, meanY - slope * meanX)
                raw = intercept + slope * n
            } else if variance > 0 {
                // 样本里条数多反而更快：噪声，不做负斜率外推，按最慢样本摊。
                let slowest = valid.max { lhs, rhs in
                    lhs.seconds / x(lhs) < rhs.seconds / x(rhs)
                } ?? valid[0]
                raw = slowest.seconds * n / x(slowest)
            } else {
                // 所有样本条数相同，斜率无从谈起：按平均单条耗时摊。
                raw = meanY * n / meanX
            }
        }
        guard raw.isFinite, raw > 0 else { return nil }
        // [T-compact-eta-cap] 用最近一条样本按条数比例换算，作为上界。
        // 拟合出来的 a + b·n 在样本少、条数跨度大时会严重高估；最近一次
        // 实测（同会话、同模型）才是最有参考价值的一条，绝不让估计超过
        // 它按比例放大后的 1.2 倍。
        let latest = valid[valid.count - 1]
        let recentProportional = latest.seconds * n / max(1, x(latest))
        let capped = min(raw, recentProportional * recentCapFactor)
        return max(minimumSeconds, capped)
    }

    /// Reserve the final 3% for persistence. Even 1,000/1,000 generated
    /// messages are not a committed marker. A revised estimate never rewinds.
    static func progressFraction(previous: Double, segment: Double, size: Int,
                                 total: Int, completed: Int, committed: Bool) -> Double {
        if committed { return 1 }
        guard total > 0 else { return 0 }
        let done = Double(max(0, completed)) + Double(max(0, size)) * max(0, min(0.98, segment))
        return min(0.97, max(previous, 0.97 * done / Double(total)))
    }
}

/// One instance per compression. Times use monotonic uptime. A retry discards
/// its failed attempt, not the last completed sibling or visible high-water mark.
struct CompactLiveEstimate {
    private struct Attempt {
        let model: String
        let size: Int
        let tokens: Int
        let start: Double
        let forecast: CompactTimeEstimate.Forecast?
        var first: Double?
        var last: Double?
        var characters = 0
        var rateStart = 0.0
        var rateBase = 0
        var rate: Double?

        mutating func receive(_ count: Int, at now: Double) {
            guard count > characters else { return }
            if first == nil || last.map({ now - $0 >= 8 }) == true {
                if first == nil { first = now }
                // Re-establish the sampling window after a network pause.
                // Its idle seconds don't describe the resumed output speed.
                rateBase = count
                rateStart = now
            }
            characters = count
            last = now
            let dt = now - rateStart
            if dt >= 3 && count - rateBase >= 32 {
                let measured = Double(count - rateBase) / dt
                if let prior = rate {
                    rate = prior * 0.65 + min(prior * 2, max(prior / 3, measured)) * 0.35
                } else {
                    rate = measured
                }
                rateStart = now
                rateBase = count
            }
        }
    }

    private var attempt: Attempt?
    private var accepted: [(model: String, sample: CompactTimeSample)] = []
    private(set) var fraction: Double = 0
    private(set) var remaining: Double?
    private(set) var waitingForData = false
    private(set) var overdue = false
    var characters: Int { accepted.reduce(0) { $0 + ($1.sample.characters ?? 0) } + (attempt?.characters ?? 0) }
    var hasForecast: Bool { attempt?.forecast != nil }

    mutating func begin(scope: String, model: String, size: Int, tokens: Int, at now: Double) {
        let siblings = accepted.filter { $0.model == model }.map(\.sample)
        let forecast = CompactTimeEstimate.forecast(scope: scope, model: model,
                                                   count: size, tokens: tokens, recent: siblings)
        attempt = Attempt(model: model, size: size, tokens: tokens, start: now, forecast: forecast)
        remaining = nil
        waitingForData = false
        overdue = false
    }

    mutating func receive(characters: Int, at now: Double) {
        attempt?.receive(characters, at: now)
    }

    mutating func tick(at now: Double, completed: Int, total: Int) {
        remaining = nil
        guard let a = attempt, total > 0, a.size > 0 else { return }
        waitingForData = a.last.map { now - $0 >= 8 } ?? false
        guard !waitingForData, let f = a.forecast else { return }
        let age = max(0, now - a.start)
        // Until the first nonempty text, waiting is the only work observed.
        // A delayed first byte can never fill the entire bar by itself.
        let waitShare = min(0.25, f.wait / f.duration)
        let portion: Double
        let left: Double
        if let first = a.first {
            let elapsed = max(0, now - first)
            if let goal = f.characters, goal > 0 {
                let output = Double(a.characters)
                portion = waitShare + (1 - waitShare) * min(1, output / goal)
                let rate = a.rate ?? (goal / f.generation)
                left = (goal - output) / rate
            } else {
                portion = waitShare + (1 - waitShare) * min(1, elapsed / f.generation)
                left = f.generation - elapsed
            }
        } else {
            portion = waitShare * min(1, age / max(1, f.wait))
            left = f.duration - age
        }
        fraction = CompactTimeEstimate.progressFraction(previous: fraction, segment: portion,
            size: a.size, total: total, completed: completed, committed: false)
        // The output length is a prediction, NOT a quota. Stop showing seconds
        // when the model outgrows it; do not repeatedly extend a fake deadline.
        // Before the first text, don't count down the whole generation
        // budget just because a slow server has not answered yet.
        if a.first == nil, f.wait > 0, age > f.wait + max(5, f.wait * 0.5) {
            overdue = true
            return
        }
        overdue = left <= 0
        guard left.isFinite, left > 0 else { return }
        let pending = max(0, total - completed - a.size)
        let siblingTime = Double(pending) / Double(a.size) * f.duration
        let estimate = left + siblingTime
        if estimate.isFinite, estimate <= 8 * 960 { remaining = estimate }
    }

    mutating func finishSegment(at now: Double, completed: Int, total: Int) {
        if let a = attempt, let first = a.first, a.characters > 0 {
            let sample = CompactTimeSample(count: a.size, seconds: now - a.start, tokens: a.tokens,
                                           firstTextSeconds: first - a.start, characters: a.characters)
            accepted.append((a.model, sample))
        }
        attempt = nil
        remaining = nil
        waitingForData = false
        overdue = false
        fraction = CompactTimeEstimate.progressFraction(previous: fraction, segment: 0,
            size: 0, total: total, completed: completed, committed: false)
    }

    /// Called only after the new marker has been saved and read back.
    func persist(scope: String) {
        for entry in accepted {
            CompactTimeEstimate.record(entry.sample, scope: scope, model: entry.model)
        }
    }
}
