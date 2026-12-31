// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

private enum SpendUI {
    static let accent = Color(UIColor { t in t.userInterfaceStyle == .dark
        ? UIColor(red: 0.47, green: 0.89, blue: 0.81, alpha: 1)
        : UIColor(red: 0.02, green: 0.40, blue: 0.37, alpha: 1) })
    static let sea = Color(red: 0.70, green: 0.98, blue: 0.93)
    static let hero = LinearGradient(colors: [Color(red: 0.09, green: 0.17, blue: 0.27),
        Color(red: 0.06, green: 0.22, blue: 0.29), Color(red: 0.05, green: 0.40, blue: 0.38)],
        startPoint: .bottomLeading, endPoint: .topTrailing)
    static func date(_ day: Date) -> String { day.formatted(.dateTime.month(.defaultDigits).day()) }
    static func time(_ stamp: Date) -> String { stamp.formatted(date: .omitted, time: .shortened) }
    static func amount(_ d: Decimal, _ code: String) -> String {
        let symbol = code == "CNY" ? "¥" : (code == "USD" ? "US$" : code + " ")
        if d > 0, d < Decimal(1) / 100000 { return "<" + symbol + "0.00001" }
        return symbol + d.formatted(.number.precision(.fractionLength(2...5)))
    }
    static func money(_ v: SpendValue, part: KeyPath<SpendMoney, Decimal> = \.sum, divisor: Int = 1) -> String {
        if v.money.isEmpty { return v.missing > 0 ? "待估算" : "0.00" }
        return v.money.keys.sorted().compactMap { code in
            guard let m = v.money[code] else { return nil }
            return amount(m[keyPath: part] / Decimal(max(1, divisor)), code)
        }.joined(separator: "  ·  ")
    }
    static func breakdown(_ v: SpendValue, includeOther: Bool = true) -> String {
        var parts: [String] = []
        if v.money.values.contains(where: { $0.allocated > 0 }) { parts.append("分摊 " + money(v, part: \.allocated)) }
        if v.money.values.contains(where: { $0.inferred > 0 }) { parts.append("估算 " + money(v, part: \.inferred)) }
        if includeOther && v.money.values.contains(where: { $0.other > 0 }) {
            parts.append("其他预计用量金额 " + money(v, part: \.other))
        }
        if v.missing > 0 { parts.append("\(v.missing) 条待估") }
        return parts.isEmpty ? (v.money.isEmpty ? "暂无用量" : "全部为预计金额") : parts.joined(separator: "  ·  ")
    }
}

private extension View {
    func spendCard() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19))
    }
    func spendHeader() -> some View {
        foregroundColor(.white).padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(SpendUI.hero, in: RoundedRectangle(cornerRadius: 20))
    }
}

private enum SpendTokenUnit: String {
    case chinese, international
    static let preferenceKey = "spendSummary.tokenUnit"

    func format(_ count: Int) -> String {
        let step: UInt = self == .chinese ? 10_000 : 1_000
        let n = count.magnitude
        guard n >= step else { return String(count) }
        let suffixes = self == .chinese ? ["万", "亿", "万亿"] : ["K", "M", "B", "T"]
        var scale = step
        var index = 0
        while index + 1 < suffixes.count && n / scale >= step {
            scale *= step
            index += 1
        }

        // 只放大余数（小于 10^12），不把大整数转成浮点数或对整个计数做乘法。
        let rounded = (n % scale * 10_000 + scale / 2) / scale
        var whole = n / scale + rounded / 10_000
        if whole == step && index + 1 < suffixes.count {
            // 例如 999.99995M 舍入后应显示 1B，而不是 1000M。
            whole = 1
            index += 1
        }
        var text = (count < 0 ? "-" : "") + String(whole)
        let fraction = rounded % 10_000
        if fraction != 0 {
            var digits = String(10_000 + fraction).dropFirst()
            while digits.last == "0" { digits.removeLast() }
            text += ".\(digits)"
        }
        return text + suffixes[index]
    }
}

private struct SpendTokenUnitPicker: View {
    @Binding var unit: SpendTokenUnit
    var body: some View {
        HStack {
            Text("Token 单位")
            Spacer(minLength: 4)
            Picker("Token 单位", selection: $unit) {
                Text("中文 · 万/亿/万亿").tag(SpendTokenUnit.chinese)
                Text("国际 · K/M/B/T").tag(SpendTokenUnit.international)
            }.pickerStyle(.menu).labelsHidden().tint(SpendUI.sea)
                .accessibilityHint("按数量自动换算，只改变 Token 的显示方式")
        }.font(.subheadline).frame(minHeight: 44)
    }
}

private struct SpendColumns: View {
    let tokens: [SpendTokens]
    let unit: SpendTokenUnit
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                VStack(alignment: .leading, spacing: 4) {
                    Text(["今日 Token", "昨日 Token", "累计 Token"][i]).opacity(0.82).font(.caption2)
                    Text(unit.format(tokens[i].total)).font(.subheadline.weight(.semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.55)
                }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            }
        }
    }
}

private struct SpendMetrics: View {
    var t: SpendTokens
    let unit: SpendTokenUnit
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(t.count) 条 · \(unit.format(t.total)) Token · 缓存命中 \(Int(t.hit * 100))%")
            Text("输入 \(unit.format(t.input)) · 输出 \(unit.format(t.output))")
            Text("读缓存 \(unit.format(t.read)) · 写缓存 \(unit.format(t.write))")
        }.font(.caption).foregroundColor(.secondary).monospacedDigit()
    }
}

@MainActor private struct SpendBalanceButton: View {
    @EnvironmentObject private var store: SpendController
    let account: SpendAccount
    var body: some View {
        if let point = account.point {
            Button { store.refresh(id: account.id) } label: {
                HStack {
                    if store.current == account.id { ProgressView() }
                    else if account.available { Image(systemName: "arrow.clockwise") }
                    Text("剩余 " + SpendUI.amount(point.amount, point.currency)).bold()
                    Spacer(minLength: 2)
                    Text((account.stale ? "旧值 · " : "") + SpendUI.time(point.at)).font(.caption)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.disabled(!account.available || store.busy)
            if point.members.count > 1 { Text("共用账户余额 · 不重复相加").font(.caption) }
        } else { Text("余额不可用").font(.subheadline).foregroundColor(.secondary) }
    }
}

@MainActor private struct SpendProviderCard: View {
    let data: SpendSnapshot, account: SpendAccount
    let unit: SpendTokenUnit
    @State private var expanded = false
    var body: some View {
        let sum = data.providerTotals[account.id] ?? SpendValue()
        let keys = data.report.orderedModels[account.id] ?? []
        VStack(alignment: .leading, spacing: 9) {
            NavigationLink(destination: SpendDetail(provider: account.id, initial: 1)) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(account.name).font(.headline)
                        Text(sum.badge).font(.caption).foregroundColor(SpendUI.accent)
                    }
                    Spacer()
                    Text(SpendUI.money(sum)).bold().multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            SpendBalanceButton(account: account)
            ForEach(Array(keys.prefix(expanded ? keys.count : 3)), id: \.self) { key in
                model(key)
            }
            if keys.count > 3 {
                Button(expanded ? "收起" : "展开全部 \(keys.count) 个模型") { expanded.toggle() }.frame(minHeight: 44)
            }
            if keys.isEmpty { Text("暂无已记录的 Token").foregroundColor(.secondary).font(.caption) }
        }.spendCard()
    }
    private func model(_ key: SpendKey) -> some View {
        let r = data.report, today = r.days[0].lines[key]?.value ?? SpendValue()
        let yesterday = r.days[1].lines[key]?.value.tokens ?? SpendTokens()
        let total = r.history[key]?.value.tokens ?? SpendTokens()
        return VStack(alignment: .leading, spacing: 9) {
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text(r.history[key]?.name ?? key.model).font(.subheadline.weight(.medium))
                Spacer()
                VStack(alignment: .trailing) {
                    Text(SpendUI.money(today)).font(.subheadline.weight(.semibold))
                    Text(today.badge).font(.caption2).foregroundColor(SpendUI.accent)
                }
            }
            SpendColumns(tokens: [today.tokens, yesterday, total], unit: unit)
        }
    }
}

@MainActor struct SpendSummarySheet: View {
    @AppStorage(SpendTokenUnit.preferenceKey) private var unit: SpendTokenUnit = .chinese
    @StateObject private var store = SpendController()
    @State private var clear = false
    @State private var help = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    if let problem = store.problem {
                        VStack(alignment: .leading) { Text(problem); Button("重新读取") { store.load() } }.spendCard()
                    }
                    if let data = store.data { dashboard(data) }
                    else if store.problem == nil {
                        ProgressView("正在本机整理用量…").frame(maxWidth: .infinity).padding(.top, 80)
                    }
                }.padding(15)
            }.background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle("今日余额用量汇总").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("说明") { help = true } }
                }
                .alert("从现在开始重新累计？", isPresented: $clear) {
                    Button("取消", role: .cancel) {}
                    Button("清零重算", role: .destructive) { store.reset(undo: false) }
                } message: { Text("只改变累计金额的起点。每日账目、Token 和服务商余额都不变，可撤销上一次清零。") }
                .sheet(isPresented: $help) { SpendHelp() }
        }.navigationViewStyle(.stack).environmentObject(store).tint(SpendUI.accent)
            .onAppear { store.start() }.onDisappear { store.stop() }
    }
    @ViewBuilder private func dashboard(_ data: SpendSnapshot) -> some View {
        let report = data.report
        overview(data)
        NavigationLink(destination: SpendDetail(provider: nil, initial: 30)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("所有服务商 · 30 天").font(.headline)
                    Spacer(); Text("看汇总 ›").foregroundColor(SpendUI.accent)
                }
                Text(SpendUI.money(report.recent)).font(.title2.bold())
                Text(SpendUI.breakdown(report.recent)).font(.caption).foregroundColor(.secondary)
            }.spendCard()
        }.buttonStyle(.plain)
        HStack {
            Text("今日服务商").font(.headline); Spacer()
            Button { store.refresh() } label: {
                Label(store.current == nil ? "一键刷新全部余额" : "正在刷新…", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }.disabled(store.busy || !data.accounts.contains(where: { $0.available }))
        }
        Text(store.status).font(.caption).foregroundColor(.secondary)
        if report.writeWarning || report.skipped > 0 {
            Text("部分记录未能写入或读取，合计可能偏低。解析异常 \(report.skipped) 条。").font(.caption)
        }
        if data.accounts.isEmpty { Text("暂无服务商。添加服务商并使用模型后可查看明细。").spendCard() }
        ForEach(data.accounts) { a in SpendProviderCard(data: data, account: a, unit: unit) }
        Text("全部会话 · 截至 " + SpendUI.time(report.updated) + "。余额分摊和估算不等于实际账单；缺少样本的用量未计入金额。")
            .font(.footnote).foregroundColor(.secondary)
    }
    private func overview(_ data: SpendSnapshot) -> some View {
        let r = data.report, v = r.days[0].value
        return VStack(alignment: .leading, spacing: 12) {
            HStack { Text("今日总消耗").bold(); Spacer(); Text(SpendUI.date(r.updated)).font(.caption) }
            Text(SpendUI.money(v)).font(.largeTitle.bold()).monospacedDigit().minimumScaleFactor(0.65)
            Text(SpendUI.breakdown(v, includeOther: false)).font(.footnote).foregroundColor(SpendUI.sea)
            if v.money.values.contains(where: { $0.other > 0 }) {
                HStack {
                    Text("其他预计用量金额")
                    Spacer()
                    Text(SpendUI.money(v, part: \.other)).monospacedDigit().bold()
                }.font(.subheadline)
            }
            SpendTokenUnitPicker(unit: $unit)
            SpendColumns(tokens: data.tokenTotals, unit: unit)
            Divider().overlay(Color.white.opacity(0.25))
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(r.reset.map { "自 " + $0.formatted(date: .abbreviated, time: .shortened) + " 起" } ?? "累计消耗 · 本机记录")
                        .font(.caption)
                    Text(SpendUI.money(r.all)).font(.title3.bold())
                    if r.all.missing > 0 { Text("另有 \(r.all.missing) 条待估").font(.caption) }
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Button("清零重算") { clear = true }.frame(minHeight: 44)
                    if r.canUndo { Button("撤销清零") { store.reset(undo: true) }.frame(minHeight: 44) }
                }.font(.subheadline).foregroundColor(SpendUI.sea).disabled(store.busy)
            }
        }.spendHeader()
    }
}

private struct SpendHelp: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            List {
                Section("余额分摊") {
                    Text("使用同一天两次余额快照之间的净减少，按各模型输入、输出、读写缓存的 Token 合计比例分摊。不是逐笔账单，外部消费和充值可能影响结果。不同币种分开显示。")
                    Text("只读取现有余额缓存。可手动顺序刷新可用余额；首次读取只建立基线。跨日、充值、换账户、额度变更或无匹配用量的差额不计为本机消费。")
                }
                Section("无余额的模型") {
                    Text("取其他账户当天使用同一模型 ID、只有这个模型参与的扣减区间，按样本金额合计 ÷ Token 合计估算。没有明细单价时这是混合均价，缓存比例和中转倍率不同都会影响结果。无法推算剩余余额。")
                    Text("已知有同模型余额渠道时，会等它产生有效扣费样本。没有同模型可比时，用当天其他模型的可靠单币种扣费合计除以对应 Token 合计，按用量估算。其他预计用量金额已计入总额一次，不改变实际余额。无样本、币种冲突或缺少归属时仍待估。旧消息有可能按会话模型推断，单列为未归属。")
                }
                Section("统计范围") {
                    Text("按本地自然日，包含今天。来自本机已记录的消息及余额快照，非实时账单。历史 Token 可回填，已删除且从未采集的用量和过去未记录的余额无法补回。缓存命中率 = 读缓存 ÷（输入 + 读缓存 + 写缓存）。")
                    Text("记录仅保留本机用量、模型标识、账户分组和余额，不含聊天内容和密钥。删除聊天不会删除已计入的统计。清零只重设累计金额起点。")
                }
            }.navigationTitle("这些金额怎么算？").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("知道了") { dismiss() } } }
        }.navigationViewStyle(.stack)
    }
}

private struct SpendRange: Sendable {
    struct Entry: Identifiable, Sendable {
        var id: Date, value: SpendValue, balance: SpendPoint?, lines: [SpendLine]
    }
    let items: [Entry], value: SpendValue, models: [SpendLine], currencies: [String]
    let adjustments: Int
    static func make(_ r: SpendReport, _ p: String?, _ n: Int) async -> Self {
        let days = n == 0 ? [r.days[1]] : Array(r.days.prefix(n))
        var total = SpendValue(), items: [Entry] = [], lines: [SpendKey: SpendLine] = [:], skipped = 0
        for day in days {
            let d = day.scoped(to: p)
            let v = d.value; total.add(v); skipped += d.adjustments
            let sorted = d.lines.values.sorted { $0.value.tokens.total > $1.value.tokens.total }
            items.append(Entry(id: d.id, value: v, balance: p.flatMap { d.balances[$0] }, lines: sorted))
            for l in sorted {
                var row = lines[l.id] ?? SpendLine(id: l.id, name: l.name)
                row.value.add(l.value); row.sources.formUnion(l.sources); lines[l.id] = row
            }
        }
        return Self(items: items, value: total, models: lines.values.sorted { $0.value.tokens.total > $1.value.tokens.total },
                    currencies: total.money.keys.sorted(), adjustments: skipped)
    }
}

@MainActor private struct SpendDetail: View {
    @AppStorage(SpendTokenUnit.preferenceKey) private var unit: SpendTokenUnit = .chinese
    @EnvironmentObject private var store: SpendController
    let provider: String?
    @State private var n: Int
    @State private var period: SpendRange?
    @State private var selected: Date?
    init(provider: String?, initial: Int) { self.provider = provider; _n = State(initialValue: initial) }
    private var title: String {
        guard let provider else { return "所有服务商" }
        return store.data?.name(provider) ?? "消费详情"
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Picker("时间范围", selection: $n) {
                    Text("今天").tag(1); Text("昨天").tag(0); Text("7 天").tag(7); Text("30 天").tag(30)
                }.pickerStyle(.segmented).onChange(of: n) { _ in period = nil; selected = nil }
                if let data = store.data, let p = period {
                    summary(p, data)
                    if p.items.count > 1 {
                        chart(p)
                        if let item = p.items.first(where: { $0.id == selected }) { dayCard(item, data, open: true) }
                    }
                    if provider == nil { shares(p, data) }
                    else {
                        Text("模型消耗").font(.headline)
                        if p.models.isEmpty { Text("这段时间暂无用量").spendCard() }
                        ForEach(p.models) { line in lineDetail(line, data).spendCard() }
                    }
                    if p.items.count > 1 {
                        Text("每日明细").font(.headline)
                        ForEach(p.items) { item in dayCard(item, data, open: false) }
                    }
                } else { ProgressView().frame(maxWidth: .infinity) }
            }.padding(15)
        }.background(Color(uiColor: .systemGroupedBackground)).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .task(id: "\(n):\(store.data?.report.updated.timeIntervalSince1970 ?? 0)") {
                guard let data = store.data else { return }
                let next = await SpendRange.make(data.report, provider, n)
                if !Task.isCancelled { period = next }
            }
    }
    private func summary(_ p: SpendRange, _ data: SpendSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                if let start = p.items.last, let end = p.items.first {
                    Text(SpendUI.date(start.id) + (n > 1 ? " – " + SpendUI.date(end.id) : "") + " · 消耗").font(.subheadline)
                }
                Text(SpendUI.money(p.value)).font(.title.bold()).monospacedDigit()
                Text(SpendUI.breakdown(p.value)).font(.footnote).foregroundColor(SpendUI.sea)
                if n > 1 { Text("日均 " + SpendUI.money(p.value, divisor: n)).font(.footnote) }
                SpendTokenUnitPicker(unit: $unit)
            }.spendHeader()
            VStack(alignment: .leading, spacing: 6) {
                if let provider, let account = data.byID[provider] {
                    if n == 0 { closing(p.items.first?.balance) }
                    else { SpendBalanceButton(account: account) }
                }
                SpendMetrics(t: p.value.tokens, unit: unit)
                if provider == nil && p.adjustments > 0 { Text("另有 \(p.adjustments) 段余额变动无法归属，未计入").font(.caption) }
                if store.current != nil || provider != nil { Text(store.status).font(.caption).foregroundColor(.secondary) }
            }.spendCard()
        }
    }
    private func chart(_ p: SpendRange) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("每日消耗 · 点柱子查看当天").font(.subheadline.bold())
            if p.currencies.isEmpty { Text("暂无可计价的样本，按 Token 展示").font(.caption) }
            ForEach(p.currencies.isEmpty ? [""] : p.currencies, id: \.self) { code in
                bars(p, code)
            }
        }.spendCard()
    }
    private func bars(_ p: SpendRange, _ code: String) -> some View {
        func amount(_ d: SpendRange.Entry) -> Double {
            if code.isEmpty { return Double(d.value.tokens.total) }
            return NSDecimalNumber(decimal: d.value.money[code]?.sum ?? 0).doubleValue
        }
        let peak = max(0.000000000001, p.items.map { amount($0) }.max() ?? 0)
        return VStack(alignment: .leading) {
            Text(code.isEmpty ? "Token" : code).font(.caption.bold())
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: 1) {
                        ForEach(p.items.reversed()) { item in
                            Button { selected = item.id } label: {
                                VStack(spacing: 7) {
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(selected == item.id ? SpendUI.accent : Color.teal.opacity(0.65))
                                        .frame(width: 19, height: amount(item) > 0 ? max(3, CGFloat(96 * amount(item) / peak)) : 1)
                                    Text(SpendUI.date(item.id)).font(.caption2)
                                }.frame(width: 44, height: 122, alignment: .bottom).contentShape(Rectangle())
                            }.id(item.id).buttonStyle(.plain)
                                .accessibilityValue(code.isEmpty ? unit.format(item.value.tokens.total) + " Token" : SpendUI.money(item.value))
                        }
                    }
                }.onAppear { if let id = p.items.first?.id { proxy.scrollTo(id, anchor: .trailing) } }
            }
        }
    }
    private func shares(_ p: SpendRange, _ data: SpendSnapshot) -> some View {
        let groups = Dictionary(grouping: p.models, by: { $0.id.provider })
        return VStack(alignment: .leading, spacing: 12) {
            Text("服务商占比 · 已计价部分").font(.headline)
            if groups.isEmpty { Text("暂无使用记录").font(.caption) }
            ForEach(groups.keys.sorted(), id: \.self) { id in
                let rows = groups[id] ?? []
                let v = SpendValue.sum(rows.map(\.value))
                Divider()
                DisclosureGroup {
                    ForEach(rows) { line in lineDetail(line, data) }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text(data.name(id)); Spacer(); Text(SpendUI.money(v)).bold() }
                        ForEach(v.money.keys.sorted(), id: \.self) { code in
                            let total = p.value.money[code]?.sum ?? 0
                            let part = v.money[code]?.sum ?? 0
                            let ratio = total > 0 ? NSDecimalNumber(decimal: part / total).doubleValue : 0
                            HStack {
                                ProgressView(value: min(1, max(0, ratio)))
                                Text(code + " " + ratio.formatted(.percent.precision(.fractionLength(1)))).font(.caption)
                            }
                        }
                    }.foregroundColor(.primary).frame(minHeight: 44)
                }
            }
        }.spendCard()
    }
    private func lineDetail(_ row: SpendLine, _ data: SpendSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.name).font(.subheadline.bold()); Spacer(); Text(SpendUI.money(row.value)).font(.subheadline.bold())
            }
            if provider == nil { Text(data.name(row.id.provider)).font(.caption).foregroundColor(.secondary) }
            Text(SpendUI.breakdown(row.value)).foregroundColor(SpendUI.accent).font(.caption)
            SpendMetrics(t: row.value.tokens, unit: unit)
            if !row.sources.isEmpty {
                DisclosureGroup("估算依据") {
                    let names = row.sources.sorted().map { data.name($0) }.joined(separator: "、")
                    Text("按每天 \(names) 的 \(row.id.model) 单模型扣减样本计算混合 Token 均价，再按日汇总。中转倍率未知。")
                        .font(.footnote).foregroundColor(.secondary)
                }.font(.footnote)
            }
        }.padding(.vertical, 5)
    }
    @ViewBuilder private func closing(_ b: SpendPoint?) -> some View {
        if let b { Text("最后余额 · " + SpendUI.time(b.at) + "  " + SpendUI.amount(b.amount, b.currency)).font(.caption) }
        else { Text("当日无余额快照").font(.caption).foregroundColor(.secondary) }
    }
    private func dayCard(_ d: SpendRange.Entry, _ data: SpendSnapshot, open: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(SpendUI.date(d.id)).bold(); Spacer(); Text(SpendUI.money(d.value)).bold() }
            if provider != nil { closing(d.balance) }
            Text(SpendUI.breakdown(d.value)).font(.caption).foregroundColor(.secondary)
            if open { ForEach(d.lines) { row in lineDetail(row, data) } }
            else if !d.lines.isEmpty {
                DisclosureGroup("\(unit.format(d.value.tokens.total)) Token · \(d.lines.count) 个模型") {
                    ForEach(d.lines) { row in lineDetail(row, data) }
                }.font(.subheadline)
            }
        }.spendCard()
    }
}
