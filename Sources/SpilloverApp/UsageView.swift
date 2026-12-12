import SwiftUI
import SpilloverCore

/// Usage analytics in two tabs: Claude (tokens from this Mac's session logs and the limits Claude
/// reported, for all accounts or one) and Delegated (work run on other providers' models).
struct UsageView: View {
    @EnvironmentObject var model: AppModel
    @State private var historyKind: UsageWindow.Kind = .sevenDay
    @State private var showTable = false

    var body: some View {
        Page(
            title: "Usage",
            subtitle: "Tokens from this machine's session logs and the limits Claude reported, plus work delegated to other providers."
        ) {
            Button(model.scanning ? "Scanning…" : "Rescan logs") {
                model.scanLocalUsage()
                model.refreshDelegate()
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(model.scanning)
        } content: {
            PageTabs(options: UsageTab.allCases.map { ($0, $0.title) }, selection: $model.usageTab)
            switch model.usageTab {
            case .claude: claudeTab
            case .delegated: delegatedTab
            }
        }
        .onAppear { model.refreshDelegate() }
        .onChange(of: model.reportDays) { _, _ in model.scanLocalUsage(rangeOnly: true) }
    }

    private var days: [Date] { Days.last(model.reportDays, now: model.now) }

    // MARK: Claude

    /// The accounts in scope: the chosen one, or all of them.
    private var scope: [Profile] {
        if let id = model.usageScope, let p = model.profile(id: id) { return [p] }
        return model.profiles
    }

    private var selected: Profile? { model.usageScope.flatMap { model.profile(id: $0) } }

    @ViewBuilder private var claudeTab: some View {
        FilterRow {
            scopePicker
        } trailing: {
            RangeControl(days: $model.reportDays)
        }
        claudeKPIs
        HStack(alignment: .top, spacing: 16) {
            tokensPerDay.frame(maxWidth: .infinity)
            VStack(spacing: 16) {
                if selected == nil { shareByAccount }
                byModel
                topFolders
            }
            .frame(width: 300)
        }
        .fixedSize(horizontal: false, vertical: true)
        limitHistory
        liveLimits
        Text("Limits come from Claude Code's statusline, which reports them with every reply, so a quiet account's reading can be old. Message content is never read; costs appear only if you add prices in ~/.spillover/prices.json.")
            .font(TypeScale.meta)
            .foregroundStyle(Ink.faint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var scopePicker: some View {
        HStack(spacing: 4) {
            scopeButton(id: nil, title: "All accounts", profile: nil)
            ForEach(model.profiles) { p in scopeButton(id: p.id, title: p.displayName, profile: p) }
        }
    }

    private func scopeButton(id: String?, title: String, profile: Profile?) -> some View {
        let chosen = model.usageScope == id || (id == nil && selected == nil)
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { model.usageScope = id }
        } label: {
            HStack(spacing: 6) {
                if let profile { Monogram(profile: profile, size: 16) }
                Text(title).font(TypeScale.body.weight(chosen ? .semibold : .regular)).fixedSize()
            }
            .foregroundStyle(chosen ? Ink.text : Ink.muted)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(chosen ? Ink.active : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var claudeKPIs: some View {
        let loaded = scope.allSatisfy { model.reports[$0.id] != nil } && !model.reports.isEmpty
        let reports = scope.compactMap { model.reports[$0.id] }
        var t = TokenTotals()
        for r in reports {
            let x = r.totals(on: days)
            t.input += x.input
            t.output += x.output
            t.cacheCreation += x.cacheCreation
            t.cacheRead += x.cacheRead
            t.messages += x.messages
        }
        let ranged = scope.compactMap { model.rangeReports[$0.id] }
        let cost = ranged.map(\.pricedCostUSD).reduce(0, +)
        let unpriced = ranged.contains { !$0.unpricedModels.isEmpty }
        let spark = days.map { d in Double(reports.map { $0.totals(on: [d]).total }.reduce(0, +)) }
        return HStack(alignment: .top, spacing: 12) {
            StatTile(label: "Tokens", value: loaded ? Fmt.tokens(t.total) : nil,
                     sub: "last \(model.reportDays) days", spark: loaded ? spark : nil)
            StatTile(label: "Replies", value: loaded ? "\(t.messages)" : nil, sub: "from Claude")
            StatTile(label: "Output", value: loaded ? Fmt.tokens(t.output) : nil, sub: "tokens written")
            StatTile(label: "Cache read", value: loaded ? Fmt.tokens(t.cacheRead) : nil, sub: "tokens reused")
            if cost > 0 {
                StatTile(label: "Est. cost", value: String(format: "$%.2f", cost) + (unpriced ? "+" : ""),
                         sub: unpriced ? "some models have no price" : "at your prices")
            } else {
                StatTile(label: "Est. cost", value: loaded ? "—" : nil, sub: "Add prices in ~/.spillover/prices.json",
                         help: "Add prices in ~/.spillover/prices.json to see an estimate")
            }
        }
    }

    private var tokensPerDay: some View {
        let series: [ChartSeries]
        if let p = selected {
            series = [ChartSeries(id: p.id, name: p.displayName, color: Identity.series(for: p))]
        } else {
            series = model.profiles.compactMap { p in
                guard let r = model.reports[p.id], r.totals(on: days).total > 0 else { return nil }
                return ChartSeries(id: p.id, name: p.displayName, color: Identity.series(for: p))
            }
        }
        let columns = days.map { d in
            StackedBars.Column(day: d, values: Dictionary(uniqueKeysWithValues: scope.map {
                ($0.id, model.reports[$0.id]?.byDay[Days.key(d)]?.total ?? 0)
            }))
        }
        let total = columns.map(\.total).reduce(0, +)
        return ChartCard(title: "Tokens per day", stretch: true) {
            if model.reports.isEmpty {
                empty("Reading session logs…")
            } else if total == 0 {
                empty(selected.map { "No Claude replies in \($0.displayName) in the last \(model.reportDays) days." }
                      ?? "No Claude replies on this Mac in the last \(model.reportDays) days.")
            } else {
                StackedBars(series: series, columns: columns, height: 260, fills: true)
            }
        }
    }

    private var shareByAccount: some View {
        let parts = model.profiles.compactMap { p -> (series: ChartSeries, value: Int)? in
            guard let r = model.reports[p.id] else { return nil }
            return (ChartSeries(id: p.id, name: p.displayName, color: Identity.series(for: p)), r.totals(on: days).total)
        }
        return Panel(padding: 20) {
            SectionHeader(title: "Share by account", font: TypeScale.section)
            if parts.allSatisfy({ $0.value == 0 }) {
                Text("No tokens yet.").font(TypeScale.body).foregroundStyle(Ink.muted)
            } else {
                ShareBar(parts: parts)
            }
        }
    }

    private func merged(_ pick: (UsageReport) -> [String: TokenTotals]) -> [(key: String, value: Int)] {
        var out: [String: Int] = [:]
        for p in scope {
            guard let r = model.rangeReports[p.id] else { continue }
            for (k, v) in pick(r) { out[k, default: 0] += v.total }
        }
        return out.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
    }

    private var rowColor: Color { selected.map { Identity.series(for: $0) } ?? Ink.data }

    private var byModel: some View {
        let models = merged(\.byModel)
        return Panel(padding: 20, stretch: true) {
            SectionHeader(title: "By model", font: TypeScale.section)
            if models.isEmpty {
                Text(model.rangeReports.isEmpty ? "Reading session logs…" : "No models yet.").font(TypeScale.body).foregroundStyle(Ink.muted)
            } else {
                RankedBars(rows: models.map { .init(id: $0.key, label: $0.key, value: $0.value, color: rowColor) })
            }
        }
    }

    private var topFolders: some View {
        let folders = merged(\.byProject)
        return Panel(padding: 20, stretch: true) {
            SectionHeader(title: "Top folders", font: TypeScale.section)
            if folders.isEmpty {
                Text(model.rangeReports.isEmpty ? "Reading session logs…" : "No folders yet.").font(TypeScale.body).foregroundStyle(Ink.muted)
            } else {
                RankedBars(rows: folders.map {
                    .init(id: $0.key, label: Fmt.folderName($0.key), detail: Fmt.parentFolder($0.key), value: $0.value, color: rowColor)
                }, limit: 4)
            }
        }
    }

    @ViewBuilder private var limitHistory: some View {
        if let p = selected {
            ChartCard(
                title: "Limit over the last 7 days",
                footnote: "Drops to zero are resets. The dashed line marks 80%, where Spillover warns you."
            ) {
                Segmented(options: [(.sevenDay, "Weekly"), (.fiveHour, "Session")], selection: $historyKind)
            } content: {
                LimitHistoryChart(points: model.history[p.id] ?? [], kind: historyKind, now: model.now, height: 170)
            }
        } else {
            Panel(padding: 20) {
                Text("Limit over the last 7 days").font(TypeScale.section).foregroundStyle(Ink.text)
                Text("Pick an account to see its limit history.").font(TypeScale.body).foregroundStyle(Ink.muted)
            }
        }
    }

    private var liveLimits: some View {
        Panel(padding: 20) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Live limits in Terminal chats").font(TypeScale.section).foregroundStyle(Ink.text)
                Text("Limits are checked every few minutes anyway. This also records them after every reply in Terminal chats, through Claude's statusline; your own statusline keeps working.")
                    .font(TypeScale.meta).foregroundStyle(Ink.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(scope.enumerated()), id: \.element.id) { i, p in
                if i > 0 { Rule() }
                HStack(spacing: 8) {
                    Monogram(profile: p, size: 18)
                    Text(p.displayName).font(TypeScale.body).foregroundStyle(Ink.text)
                    Spacer()
                    Toggle("Live limits for \(p.displayName)", isOn: Binding(
                        get: { model.statuslineOn[p.id] ?? false },
                        set: { model.setStatusline(p, on: $0) }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
            }
        }
    }

    // MARK: Delegated

    private var setUp: Bool { !(model.delegateState?.providers.isEmpty ?? true) }

    @ViewBuilder private var delegatedTab: some View {
        if model.delegateState == nil {
            Color.clear.frame(height: StatTile.height)
        } else if !setUp {
            Panel(padding: 20) {
                Text("No delegates yet").font(TypeScale.section).foregroundStyle(Ink.text)
                Text("Delegates run bounded work, such as bulk reading, drafts and first-pass reviews, on models from other providers, so it does not count against your Claude limits.")
                    .font(TypeScale.body).foregroundStyle(Ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set up delegates") { model.selectedSection = .delegates }.buttonStyle(PrimaryButtonStyle())
            }
        } else {
            FilterRow {
                EmptyView()
            } trailing: {
                RangeControl(days: $model.reportDays)
            }
            delegatedContent
        }
    }

    private var delegatedRows: [Delegates.UsageRow] {
        let since = Days.key(Days.start(model.reportDays, now: model.now))
        return model.delegateUsage.filter { $0.day >= since }
    }

    @ViewBuilder private var delegatedContent: some View {
        let rows = delegatedRows
        let order = DelegateSeries.order(model.delegateUsage)
        let requests = rows.map(\.requests).reduce(0, +)
        let failed = rows.map(\.failures).reduce(0, +)
        let input = rows.map(\.inputTokens).reduce(0, +)
        let output = rows.map(\.outputTokens).reduce(0, +)
        var perModel: [String: (tokens: Int, requests: Int)] = [:]
        let _ = rows.forEach { r in
            let cur = perModel[r.model] ?? (0, 0)
            perModel[r.model] = (cur.tokens + r.inputTokens + r.outputTokens, cur.requests + r.requests)
        }
        let ranked = perModel.sorted { ($0.value.tokens, $1.key) > ($1.value.tokens, $0.key) }
        let spark = days.map { d in Double(rows.filter { $0.day == Days.key(d) }.map(\.requests).reduce(0, +)) }

        HStack(alignment: .top, spacing: 12) {
            StatTile(label: "Requests", value: "\(requests)", sub: "last \(model.reportDays) days", spark: spark)
            StatTile(label: "Tokens", value: Fmt.tokens(input + output), sub: "in \(Fmt.tokens(input)) / out \(Fmt.tokens(output))")
            StatTile(
                label: "Failed", value: requests == 0 ? "0" : "\(failed) · \(Fmt.percent(Double(failed) * 100 / Double(requests)))",
                sub: failed > 0 ? "of \(Fmt.plural(requests, "request"))" : "none failed",
                tone: failed > 0 ? .negative : .neutral, icon: failed > 0 ? "exclamationmark.triangle.fill" : nil)
            StatTile(label: "Models used", value: "\(perModel.count)", sub: ranked.first.map { "busiest: \($0.key)" } ?? "none yet")
        }

        HStack(alignment: .top, spacing: 16) {
            ChartCard(title: "Tokens per day", stretch: true) {
                if rows.isEmpty {
                    empty("No delegated requests in the last \(model.reportDays) days.")
                } else {
                    let series = DelegateSeries.series(for: rows, order: order)
                    let columns = days.map { d -> StackedBars.Column in
                        var values: [String: Int] = [:]
                        for r in rows where r.day == Days.key(d) {
                            values[DelegateSeries.id(for: r.model, order: order), default: 0] += r.inputTokens + r.outputTokens
                        }
                        return StackedBars.Column(day: d, values: values)
                    }
                    StackedBars(series: series, columns: columns, height: 260, fills: true)
                }
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 16) {
                Panel(padding: 20, stretch: true) {
                    SectionHeader(title: "By model", font: TypeScale.section)
                    if ranked.isEmpty {
                        Text("No requests yet.").font(TypeScale.body).foregroundStyle(Ink.muted)
                    } else {
                        RankedBars(rows: ranked.map {
                            .init(id: $0.key, label: $0.key, detail: Fmt.plural($0.value.requests, "request"),
                                  value: $0.value.tokens, color: DelegateSeries.color(for: $0.key, order: order))
                        })
                    }
                }
                tiersNow
            }
            .frame(width: 300)
        }
        .fixedSize(horizontal: false, vertical: true)

        mediaPanel
        table(rows)
    }

    /// Images and videos made in the range, by model. Shown once any were made or a list is set.
    @ViewBuilder private var mediaPanel: some View {
        let since = Days.key(Days.start(model.reportDays, now: model.now))
        let rows = model.delegateMedia.filter { ($0.day ?? "") >= since }
        var byModel: [String: Delegates.MediaTotals] = [:]
        let _ = rows.forEach { r in
            var t = byModel[r.kind.rawValue + "|" + r.model] ?? Delegates.MediaTotals(model: r.model, kind: r.kind)
            t.made += r.made
            t.runs += r.runs
            t.failures += r.failures
            t.videoSeconds += r.videoSeconds
            t.generationSeconds += r.generationSeconds
            byModel[r.kind.rawValue + "|" + r.model] = t
        }
        let totals = byModel.values.sorted { ($0.kind.rawValue, $1.made, $0.model) < ($1.kind.rawValue, $0.made, $1.model) }
        let lists = model.delegateState?.media
        if !rows.isEmpty || !(lists?.image.isEmpty ?? true) || !(lists?.video.isEmpty ?? true) {
            Panel(padding: 20) {
                SectionHeader(title: "Images and video", font: TypeScale.section) {
                    Button("Change in Delegates") {
                        model.delegatesTab = .media
                        model.selectedSection = .delegates
                    }
                    .buttonStyle(LinkButtonStyle())
                }
                if totals.isEmpty {
                    Text("None made in the last \(model.reportDays) days.").font(TypeScale.body).foregroundStyle(Ink.muted)
                } else {
                    let images = totals.filter { $0.kind == .image }.map(\.made).reduce(0, +)
                    let videos = totals.filter { $0.kind == .video }.map(\.made).reduce(0, +)
                    let seconds = totals.map(\.videoSeconds).reduce(0, +)
                    Text("\(Fmt.plural(images, "image")) and \(Fmt.plural(videos, "video"))\(seconds > 0 ? " (\(Int(seconds.rounded()))s of video)" : "") made off your Claude limits.")
                        .font(TypeScale.body).foregroundStyle(Ink.muted)
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        GridRow {
                            ForEach(["Model", "Kind", "Made", "Failed", "Time each"], id: \.self) { h in
                                Text(h).font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
                                    .gridColumnAlignment(h == "Model" || h == "Kind" ? .leading : .trailing)
                            }
                        }
                        ForEach(totals, id: \.model) { t in
                            GridRow {
                                Text(t.model).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                                Text(t.kind == .image ? "Image" : "Video").font(TypeScale.body).foregroundStyle(Ink.muted)
                                cell("\(t.made)")
                                cell("\(t.failures)", tone: t.failures > 0 ? .negative : .neutral)
                                cell(t.runs - t.failures > 0 ? "\(Int((t.generationSeconds / Double(max(1, t.runs))).rounded()))s" : "–")
                            }
                        }
                    }
                }
            }
        }
    }

    private var tiersNow: some View {
        let state = model.delegateState
        return Panel(padding: 20, stretch: true) {
            SectionHeader(title: "Tiers now", font: TypeScale.section) {
                Button("Change in Delegates") {
                    model.delegatesTab = .routing
                    model.selectedSection = .delegates
                }
                .buttonStyle(LinkButtonStyle())
            }
            ForEach(state?.tiers ?? [], id: \.tier) { t in
                HStack(spacing: 8) {
                    Text(t.title).font(TypeScale.body).foregroundStyle(Ink.muted).frame(width: 70, alignment: .leading)
                    if let m = t.currentModel {
                        ModelHealthDot(state: state, model: m)
                        Text(m).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("Not set").font(TypeScale.body).foregroundStyle(Ink.faint)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func table(_ rows: [Delegates.UsageRow]) -> some View {
        Panel(padding: 20) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showTable.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: showTable ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold))
                    Text(showTable ? "Hide table" : "Show table")
                    Text("· every day and model in this range").foregroundStyle(Ink.faint)
                }
                .font(TypeScale.meta.weight(.medium)).foregroundStyle(Ink.data)
            }
            .buttonStyle(.plain)
            if showTable {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        ForEach(["Day", "Model", "Requests", "Failed", "Tokens in", "Tokens out"], id: \.self) { h in
                            Text(h).font(TypeScale.metaStrong).foregroundStyle(Ink.muted)
                                .gridColumnAlignment(h == "Day" || h == "Model" ? .leading : .trailing)
                        }
                    }
                    ForEach(rows.reversed(), id: \.key) { r in
                        GridRow {
                            Text(r.day).font(TypeScale.body.monospacedDigit()).foregroundStyle(Ink.muted)
                            Text(r.model).font(TypeScale.body).foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle)
                            cell("\(r.requests)")
                            cell("\(r.failures)", tone: r.failures > 0 ? .negative : .neutral)
                            cell(Fmt.tokens(r.inputTokens))
                            cell(Fmt.tokens(r.outputTokens))
                        }
                    }
                }
            }
        }
    }

    private func cell(_ text: String, tone: Tone = .neutral) -> some View {
        Text(text).font(TypeScale.body.monospacedDigit())
            .foregroundStyle(tone == .neutral ? Ink.text : Ink.tone(tone))
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(TypeScale.body)
            .foregroundStyle(Ink.muted)
            .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
    }
}

extension Delegates.UsageRow {
    /// One row per day and model.
    var key: String { day + "|" + model }
}
