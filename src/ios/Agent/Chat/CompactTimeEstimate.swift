// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// [T-compact-eta] 一次成功压缩的样本：压了多少条历史、用了多久。
struct CompactTimeSample: Codable, Equatable {
    let count: Int
    let seconds: Double
    /// [T-compact-eta-tokens] 这一批历史估算出的输入 token 数。
    ///
    /// 耗时主要由送进摘要模型的内容量决定，条数只是它的代理：一条 20 万字符的
    /// 工具输出和一条 "ok" 都算一条，按条数拟合的误差就来自这里。旧样本没有
    /// 这个字段（解码为 nil），仍在条数口径下使用。
    var tokens: Int? = nil
}

/// [T-compact-eta] 按「条数 → 耗时」换算下一次压缩的预计时长。
///
/// 旧做法只记住上一次整次耗时，下一次无论要压多少条都倒计时同样的秒数：
/// 压 100 条花 1 分钟，下次压 200 条仍倒计时 1 分钟，一进去就超时、只能靠
/// 每 25% 一次的延长追。这里改成按样本换算。
///
/// 算法：
/// - 只有一个样本时按纯比例 `t × 条数 / 样本条数` —— 压缩耗时里有一部分是固定
///   开销（准备历史、请求本身），条数少时纯比例会低估，所以只有单样本才用它。
/// - 两个及以上样本做最小二乘拟合 `t = a + b × 条数`：`b` 是每条历史摊到的
///   时间，`a` 是那份固定开销。`a` 夹到非负、`b` 非正时退回纯比例（样本噪声
///   导致的负斜率没有物理意义，不能拿来外推）。
/// - 样本按会话存一份、全局存一份；本会话有样本就只用本会话的，没有才回落全局
///   （和 `compact.duration.last.*` 的既有口径一致）。
///
/// 只记成功落库的那一次：失败/取消的耗时不是"压这么多条要多久"的证据。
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
    static let globalSamplesKey = "compact.samples.global"

    // MARK: - 样本读写

    static func record(count: Int, tokens: Int = 0, seconds: Double, scope: String) {
        guard count > 0, seconds.isFinite, seconds > 0 else { return }
        let sample = CompactTimeSample(count: count, seconds: seconds,
                                       tokens: tokens > 0 ? tokens : nil)
        for key in [samplesKey(scope: scope), globalSamplesKey] {
            var list = load(key: key)
            list.append(sample)
            if list.count > maxSamples { list.removeFirst(list.count - maxSamples) }
            save(list, key: key)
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

    /// 压 `count` 条历史预计要多久；没有可用样本时返回 nil（调用方退回旧行为）。
    /// [T-compact-eta-tokens] 有 token 口径的样本时优先按 token 拟合：
    /// 同样是"压多少内容"，token 比条数贴近真实工作量（一条大工具输出抵几十条
    /// 小消息）。样本里一条 token 都没有时退回条数口径。
    static func estimate(count: Int, tokens: Int = 0, scope: String) -> Double? {
        guard count > 0 else { return nil }
        let own = load(key: samplesKey(scope: scope))
        let samples = own.isEmpty ? load(key: globalSamplesKey) : own
        if tokens > 0, samples.contains(where: { ($0.tokens ?? 0) > 0 }) {
            return fitTokens(samples, tokens: tokens)
        }
        return fit(samples, count: count)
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

    /// [T-compact-progress] 进度条的显示比例：以**时间轴**为主，条数轴只当"地板"。
    ///
    /// 原来是 `已完成条数 / (总条数+1)`，只有分段真正压完才跳一格 —— 生成摘要
    /// 期间它完全不动，所以看起来像根卡住的条，不是进度条。改成跟倒计时同一个
    /// 时间轴：
    ///
    /// - 时间轴 = 已用 / 预计，每秒往前爬（段生成期间也在动）；
    /// - 条数轴 = 已完成 / (总条数+1)，真实分段进度，作为**地板**；
    /// - 取较大者：时间轴让条平滑前进，某段突然压完时条立刻吃掉那段真实进度；
    /// - 未提交前时间轴封顶 0.97 —— 走满不等于完成。真超时了计时器会把
    ///   `expected` 顶到"已用 + 兜底时长"，比例自然回落（比如 0.97 → 0.7），
    ///   条退回一点接着走，而不是停在 100% 干等；
    /// - 没有样本（首次压缩，`expected == nil`）时退回纯条数轴。
    ///
    /// 注意不能取较小值：生成摘要时已完成条数是 0，取较小值进度条会一直是 0，
    /// 正是要修的那个毛病。
    static func progressFraction(expected: Double?, elapsed: Int, total: Int,
                                 completed: Int, committed: Bool) -> Double {
        if committed { return 1 }
        // 分母 +1 与旧口径一致：压完所有条之后还有"保存摘要标记"一步。
        let countAxis = total > 0
            ? min(1, max(0, Double(completed) / Double(total + 1)))
            : 0
        guard let expected, expected > 0 else { return countAxis }
        let timeAxis = min(0.97, max(0, Double(max(0, elapsed)) / expected))
        return max(countAxis, timeAxis)
    }

    /// 本次压缩的预计剩余秒数。
    ///
    /// 两个来源取较小值，保证倒计时只减不增：
    /// - 时间轴：`预计总时长 - 已用`（平滑，始终在走）；
    /// - 进度轴：摘要压到 `completed / (total+1)` 时按未完成比例折算
    ///   （分母 +1 与 `compactProgressFraction` 一致：压完后还有"保存标记"一步）。
    /// 后半段常常比前半段快，进度轴能让它提前收敛；前半段进度还没动时
    /// 进度轴偏大，`min` 会让时间轴说了算，不会出现"倒计时突然跳回去"。
    static func remainingSeconds(expected: Double, elapsed: Int, total: Int, completed: Int) -> Double {
        let byClock = max(0, expected - Double(elapsed))
        guard total > 0, completed > 0 else { return byClock }
        let fraction = min(1, max(0, Double(completed) / Double(total + 1)))
        return max(0, min(byClock, expected * (1 - fraction)))
    }
}
